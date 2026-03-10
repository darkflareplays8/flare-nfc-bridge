using System;
using System.Collections.Generic;
using System.IO;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;

namespace NFCBridgeWindows;

/// <summary>
/// Connects to the iPhone NFC Bridge app over usbmuxd (USB, via iTunes/Apple Mobile Device Service)
/// or falls back to direct Wi-Fi TCP if USB fails.
/// </summary>
public class BridgeClient : IDisposable
{
    // ── Events ──────────────────────────────────────────────────────────────
    public event Action<string>? OnLog;
    public event Action<bool>? OnConnected;
    public event Action<NFCTag>? OnTagReceived;
    public event Action<string>? OnError;
    public event Action? OnScanning;

    // ── Config ───────────────────────────────────────────────────────────────
    private const int PhonePort = 5555;
    private const int UsbmuxdPort = 27015; // default Windows usbmuxd port
    private const int PingIntervalMs = 5000;

    // ── State ────────────────────────────────────────────────────────────────
    private TcpClient? _tcp;
    private StreamWriter? _writer;
    private StreamReader? _reader;
    private CancellationTokenSource? _cts;
    private string _transport = "usb";

    public bool IsConnected { get; private set; }
    public string Transport => _transport;

    // ── Public API ───────────────────────────────────────────────────────────

    public async Task ConnectAsync(string? wifiIp = null, CancellationToken ct = default)
    {
        _cts = CancellationTokenSource.CreateLinkedTokenSource(ct);

        // Try USB first
        bool usbOk = await TryConnectUsbAsync(_cts.Token);
        if (!usbOk)
        {
            Log("USB failed — trying Wi-Fi…");
            _transport = "wifi";
            if (wifiIp != null)
                await ConnectWifiAsync(wifiIp, _cts.Token);
            else
                await DiscoverAndConnectAsync(_cts.Token);
        }
    }

    public async Task SendCommandAsync(string cmd)
    {
        if (_writer == null) return;
        var msg = JsonSerializer.Serialize(new { cmd });
        Log($"→ {msg}");
        await _writer.WriteLineAsync(msg);
        await _writer.FlushAsync();
    }

    public Task ScanAsync() => SendCommandAsync("scan");
    public Task ScanLoopAsync() => SendCommandAsync("scan_loop");
    public Task StopAsync() => SendCommandAsync("stop");

    public void Disconnect()
    {
        _cts?.Cancel();
        _tcp?.Close();
        IsConnected = false;
        OnConnected?.Invoke(false);
    }

    // ── USB (usbmuxd) ────────────────────────────────────────────────────────

    private async Task<bool> TryConnectUsbAsync(CancellationToken ct)
    {
        Log("Trying USB via usbmuxd…");
        try
        {
            // usbmuxd on Windows (installed with iTunes) tunnels iPhone TCP ports.
            // We use the usbmuxd protocol to request port forwarding, then talk TCP normally.
            var tcp = new TcpClient();
            await tcp.ConnectAsync("127.0.0.1", UsbmuxdPort, ct);

            // Send usbmuxd CONNECT packet to forward PhonePort
            var deviceId = await GetFirstDeviceIdAsync(tcp, ct);
            if (deviceId < 0)
            {
                tcp.Close();
                Log("No iPhone found via usbmuxd");
                return false;
            }

            bool tunnelOk = await RequestPortForwardAsync(tcp, deviceId, PhonePort, ct);
            if (!tunnelOk)
            {
                tcp.Close();
                return false;
            }

            Log($"USB tunnel established → iPhone:{PhonePort}");
            await FinishConnect(tcp, "usb", ct);
            return true;
        }
        catch (Exception ex)
        {
            Log($"USB error: {ex.Message}");
            return false;
        }
    }

    // ── usbmuxd Protocol ─────────────────────────────────────────────────────
    // Binary plist-based protocol. All multi-byte values are big-endian.
    // Packet: [length:4][version:4][type:4][tag:4][payload]

    private static readonly byte[] PlistHeader = Encoding.UTF8.GetBytes(
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n" +
        "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" " +
        "\"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n" +
        "<plist version=\"1.0\">\n");

    private async Task<int> GetFirstDeviceIdAsync(TcpClient tcp, CancellationToken ct)
    {
        // Send ListDevices request
        var payload = PlistHeader +
            "<dict><key>MessageType</key><string>ListDevices</string>" +
            "<key>ClientVersionString</key><string>NFCBridge</string>" +
            "<key>ProgName</key><string>NFCBridge</string></dict></plist>\n";
        await SendUsbmuxdPacketAsync(tcp, 8 /*plist*/, 1, Encoding.UTF8.GetBytes(payload), ct);

        var response = await ReadUsbmuxdPacketAsync(tcp, ct);
        var xml = Encoding.UTF8.GetString(response);

        // Simple string search for DeviceID — avoids dragging in full plist parser
        int idx = xml.IndexOf("<key>DeviceID</key>", StringComparison.OrdinalIgnoreCase);
        if (idx < 0) return -1;
        int intStart = xml.IndexOf("<integer>", idx) + 9;
        int intEnd = xml.IndexOf("</integer>", intStart);
        if (intStart < 9 || intEnd < 0) return -1;
        return int.TryParse(xml[intStart..intEnd], out int id) ? id : -1;
    }

    private async Task<bool> RequestPortForwardAsync(TcpClient tcp, int deviceId, int port, CancellationToken ct)
    {
        var payload = PlistHeader +
            $"<dict><key>MessageType</key><string>Connect</string>" +
            $"<key>DeviceID</key><integer>{deviceId}</integer>" +
            $"<key>PortNumber</key><integer>{((port & 0xFF) << 8) | ((port >> 8) & 0xFF)}</integer>" +
            $"<key>ProgName</key><string>NFCBridge</string></dict></plist>\n";
        await SendUsbmuxdPacketAsync(tcp, 8, 2, Encoding.UTF8.GetBytes(payload), ct);

        var response = await ReadUsbmuxdPacketAsync(tcp, ct);
        var xml = Encoding.UTF8.GetString(response);
        // Result 0 = success
        return xml.Contains("<key>Number</key>") && xml.Contains("<integer>0</integer>");
    }

    private static async Task SendUsbmuxdPacketAsync(TcpClient tcp, uint version, uint type, byte[] payload, CancellationToken ct)
    {
        uint length = (uint)(16 + payload.Length);
        var header = new byte[16];
        WriteBE(header, 0, length);
        WriteBE(header, 4, version);
        WriteBE(header, 8, type);
        WriteBE(header, 12, 1u); // tag
        await tcp.GetStream().WriteAsync(header, ct);
        await tcp.GetStream().WriteAsync(payload, ct);
    }

    private static async Task<byte[]> ReadUsbmuxdPacketAsync(TcpClient tcp, CancellationToken ct)
    {
        var header = new byte[16];
        await tcp.GetStream().ReadExactlyAsync(header, ct);
        uint length = ReadBE(header, 0);
        int payloadLen = (int)(length - 16);
        var payload = new byte[payloadLen];
        if (payloadLen > 0)
            await tcp.GetStream().ReadExactlyAsync(payload, ct);
        return payload;
    }

    private static void WriteBE(byte[] buf, int offset, uint val)
    {
        buf[offset]     = (byte)(val >> 24);
        buf[offset + 1] = (byte)(val >> 16);
        buf[offset + 2] = (byte)(val >> 8);
        buf[offset + 3] = (byte)(val);
    }
    private static uint ReadBE(byte[] buf, int offset) =>
        ((uint)buf[offset] << 24) | ((uint)buf[offset+1] << 16) |
        ((uint)buf[offset+2] << 8) | buf[offset+3];

    // ── Wi-Fi fallback ───────────────────────────────────────────────────────

    private async Task ConnectWifiAsync(string ip, CancellationToken ct)
    {
        Log($"Connecting Wi-Fi → {ip}:{PhonePort}");
        var tcp = new TcpClient();
        await tcp.ConnectAsync(ip, PhonePort, ct);
        await FinishConnect(tcp, "wifi", ct);
    }

    private async Task DiscoverAndConnectAsync(CancellationToken ct)
    {
        // mDNS discovery for _nfcbridge._tcp
        // Requires Tmds.MDns package
        Log("mDNS discovery for _nfcbridge._tcp…");
        // Placeholder — in production use Tmds.MDns or Zeroconf
        OnError?.Invoke("Wi-Fi discovery: enter iPhone IP manually");
    }

    // ── Common connect finish ─────────────────────────────────────────────────

    private async Task FinishConnect(TcpClient tcp, string transport, CancellationToken ct)
    {
        _tcp = tcp;
        _transport = transport;
        var stream = tcp.GetStream();
        _writer = new StreamWriter(stream, Encoding.UTF8) { AutoFlush = false };
        _reader = new StreamReader(stream, Encoding.UTF8);
        IsConnected = true;
        OnConnected?.Invoke(true);

        _ = Task.Run(() => ReadLoopAsync(ct), ct);
        _ = Task.Run(() => PingLoopAsync(ct), ct);
    }

    // ── Read loop ─────────────────────────────────────────────────────────────

    private async Task ReadLoopAsync(CancellationToken ct)
    {
        try
        {
            while (!ct.IsCancellationRequested)
            {
                var line = await _reader!.ReadLineAsync(ct);
                if (line == null) break;
                Log($"← {line}");
                HandleIncoming(line);
            }
        }
        catch (Exception ex) when (!ct.IsCancellationRequested)
        {
            Log($"Read error: {ex.Message}");
        }
        IsConnected = false;
        OnConnected?.Invoke(false);
        Log("Disconnected");
    }

    private void HandleIncoming(string json)
    {
        try
        {
            using var doc = JsonDocument.Parse(json);
            var root = doc.RootElement;
            var type = root.GetProperty("type").GetString();
            switch (type)
            {
                case "scanning":
                    OnScanning?.Invoke();
                    break;
                case "tag":
                    var tag = new NFCTag
                    {
                        UID = root.TryGetProperty("uid", out var uid) ? uid.GetString() ?? "" : "",
                        Tech = root.TryGetProperty("tech", out var tech) ? tech.GetString() ?? "" : "",
                        Records = ParseRecords(root),
                        Timestamp = DateTime.Now
                    };
                    OnTagReceived?.Invoke(tag);
                    break;
                case "error":
                    var msg = root.TryGetProperty("message", out var m) ? m.GetString() ?? "" : "";
                    OnError?.Invoke(msg);
                    break;
                case "ready":
                    Log("iPhone ready");
                    break;
            }
        }
        catch (Exception ex)
        {
            Log($"Parse error: {ex.Message}");
        }
    }

    private static List<NDEFRecord> ParseRecords(JsonElement root)
    {
        var list = new List<NDEFRecord>();
        if (!root.TryGetProperty("records", out var arr)) return list;
        foreach (var r in arr.EnumerateArray())
        {
            list.Add(new NDEFRecord
            {
                TNF = r.TryGetProperty("tnf", out var tnf) ? tnf.GetByte() : (byte)0,
                Type = r.TryGetProperty("type", out var t) ? t.GetString() ?? "" : "",
                Payload = r.TryGetProperty("payload", out var p) ? p.GetString() ?? "" : "",
                LanguageCode = r.TryGetProperty("languageCode", out var lc) ? lc.GetString() : null
            });
        }
        return list;
    }

    // ── Ping loop ─────────────────────────────────────────────────────────────

    private async Task PingLoopAsync(CancellationToken ct)
    {
        while (!ct.IsCancellationRequested)
        {
            await Task.Delay(PingIntervalMs, ct);
            if (IsConnected) await SendCommandAsync("ping");
        }
    }

    private void Log(string msg) => OnLog?.Invoke(msg);

    public void Dispose() => Disconnect();
}

// ── Model ─────────────────────────────────────────────────────────────────────

public class NFCTag
{
    public string UID { get; set; } = "";
    public string Tech { get; set; } = "";
    public List<NDEFRecord> Records { get; set; } = new();
    public DateTime Timestamp { get; set; }
    public string FirstPayload => Records.Count > 0 ? Records[0].Payload : "";
    public string TimeString => Timestamp.ToString("HH:mm:ss");
}

public class NDEFRecord
{
    public byte TNF { get; set; }
    public string Type { get; set; } = "";
    public string Payload { get; set; } = "";
    public string? LanguageCode { get; set; }
}
