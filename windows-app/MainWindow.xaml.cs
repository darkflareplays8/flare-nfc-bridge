using System;
using System.Collections.ObjectModel;
using System.Windows;
using System.Windows.Media;
using System.Windows.Threading;

namespace NFCBridgeWindows;

public partial class MainWindow : Window
{
    private BridgeClient? _client;
    private readonly ObservableCollection<NFCTag> _tags = new();
    private readonly DispatcherTimer _reconnectTimer;
    private string _logBuffer = "";

    public MainWindow()
    {
        InitializeComponent();
        TagList.ItemsSource = _tags;

        _reconnectTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(8) };
        _reconnectTimer.Tick += (_, _) => _ = ConnectAsync();
    }

    protected override async void OnContentRendered(EventArgs e)
    {
        base.OnContentRendered(e);
        await ConnectAsync();
    }

    // ── Connection ─────────────────────────────────────────────────────────

    private async System.Threading.Tasks.Task ConnectAsync()
    {
        _reconnectTimer.Stop();
        _client?.Disconnect();
        _client?.Dispose();

        SetStatus("Connecting…", "Trying USB then Wi-Fi…", "#FF8C00", "Disconnected");
        BtnScan.IsEnabled = false;
        BtnScanLoop.IsEnabled = false;
        BtnStop.IsEnabled = false;

        _client = new BridgeClient();
        _client.OnLog += msg => AppendLog(msg);
        _client.OnConnected += connected => Dispatcher.Invoke(() => OnConnectionChanged(connected));
        _client.OnTagReceived += tag => Dispatcher.Invoke(() => OnTagReceived(tag));
        _client.OnError += err => Dispatcher.Invoke(() => OnRemoteError(err));
        _client.OnScanning += () => Dispatcher.Invoke(() =>
        {
            SetStatus("Scanning…", "Hold iPhone near an NFC tag", "#FF8C00", "Scanning");
        });

        var wifiIp = TxtWifiIp.Text.Trim();
        await _client.ConnectAsync(string.IsNullOrEmpty(wifiIp) ? null : wifiIp);
    }

    // ── Event Handlers ──────────────────────────────────────────────────────

    private void OnConnectionChanged(bool connected)
    {
        if (connected)
        {
            _reconnectTimer.Stop();
            var transport = _client?.Transport ?? "usb";
            var label = transport == "usb" ? "● USB (usbmuxd)" : "● Wi-Fi";
            TransportBadge.Text = label;
            SetStatus("iPhone connected", "Press Scan to read an NFC tag", "#22CC66", "Connected");
            BtnScan.IsEnabled = true;
            BtnScanLoop.IsEnabled = true;
            BtnStop.IsEnabled = false;
        }
        else
        {
            SetStatus("Disconnected", "Retrying in 8 seconds…", "#CC4400", "Disconnected");
            BtnScan.IsEnabled = false;
            BtnScanLoop.IsEnabled = false;
            BtnStop.IsEnabled = false;
            _reconnectTimer.Start();
        }
    }

    private void OnTagReceived(NFCTag tag)
    {
        _tags.Insert(0, tag);
        if (_tags.Count > 50) _tags.RemoveAt(_tags.Count - 1);
        EmptyState.Visibility = Visibility.Collapsed;

        SetStatus($"Tag: {tag.UID}", tag.FirstPayload.Length > 0 ? tag.FirstPayload : tag.Tech,
                  "#22CC66", "Connected");
        BtnScan.IsEnabled = true;
        BtnStop.IsEnabled = false;
    }

    private void OnRemoteError(string msg)
    {
        AppendLog($"Error: {msg}");
        SetStatus("Error", msg, "#CC2200", "Connected");
    }

    // ── Button Clicks ───────────────────────────────────────────────────────

    private async void BtnScan_Click(object sender, RoutedEventArgs e)
    {
        if (_client == null) return;
        BtnScan.IsEnabled = false;
        BtnStop.IsEnabled = true;
        SetStatus("Waiting for tag…", "Hold iPhone near NFC tag", "#FF8C00", "Scanning");
        await _client.ScanAsync();
    }

    private async void BtnScanLoop_Click(object sender, RoutedEventArgs e)
    {
        if (_client == null) return;
        BtnScan.IsEnabled = false;
        BtnStop.IsEnabled = true;
        SetStatus("Continuous scan", "Tap tags to iPhone — reading continuously", "#FF8C00", "Scanning");
        await _client.ScanLoopAsync();
    }

    private async void BtnStop_Click(object sender, RoutedEventArgs e)
    {
        if (_client == null) return;
        BtnStop.IsEnabled = false;
        BtnScan.IsEnabled = true;
        await _client.StopAsync();
        SetStatus("Stopped", "Press Scan to read a tag", "#22CC66", "Connected");
    }

    private async void BtnConnect_Click(object sender, RoutedEventArgs e)
    {
        await ConnectAsync();
    }

    // ── UI Helpers ───────────────────────────────────────────────────────────

    private void SetStatus(string main, string sub, string dotColor, string label)
    {
        MainStatus.Text = main;
        SubStatus.Text = sub;
        StatusDot.Fill = new SolidColorBrush((Color)ColorConverter.ConvertFromString(dotColor));
        StatusLabel.Text = label;
        StatusLabel.Foreground = new SolidColorBrush((Color)ColorConverter.ConvertFromString(dotColor));
    }

    private void AppendLog(string msg)
    {
        Dispatcher.Invoke(() =>
        {
            var ts = DateTime.Now.ToString("HH:mm:ss");
            _logBuffer += $"[{ts}] {msg}\n";
            // Keep last ~3000 chars
            if (_logBuffer.Length > 3000)
                _logBuffer = _logBuffer[^2500..];
            LogBox.Text = _logBuffer;
            LogScroller.ScrollToBottom();
        });
    }

    protected override void OnClosed(EventArgs e)
    {
        _client?.Disconnect();
        base.OnClosed(e);
    }
}
