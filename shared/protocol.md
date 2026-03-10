# NFC Bridge Protocol

## Transport
- **USB (primary):** TCP over usbmuxd tunnel. iPhone listens on port 5555. Windows connects via libimobiledevice/usbmuxd on the same port.
- **Wi-Fi (fallback):** iPhone advertises via Bonjour (_nfcbridge._tcp, port 5555). Windows discovers and connects directly to iPhone's IP.

## Message Format (JSON, newline-delimited)
Each message is a single JSON object terminated by `\n`.

### Windows → iPhone (commands)
```json
{ "cmd": "scan" }         // trigger a single NFC scan
{ "cmd": "scan_loop" }    // keep scanning continuously
{ "cmd": "stop" }         // stop scanning
{ "cmd": "ping" }         // keep-alive
```

### iPhone → Windows (responses)
```json
{ "type": "ready", "version": "1.0", "transport": "usb" }
{ "type": "scanning" }
{ "type": "tag", "uid": "04:A1:B2:C3", "tech": "NDEF", "records": [...], "raw": "..." }
{ "type": "error", "message": "No NFC hardware" }
{ "type": "pong" }
```

### NDEF Record Object
```json
{
  "tnf": 1,
  "type": "T",
  "payload": "Hello World",
  "languageCode": "en"
}
```
