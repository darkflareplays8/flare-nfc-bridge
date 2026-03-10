import Foundation
import Network

// MARK: - Protocol Types

struct NFCCommand: Codable {
    let cmd: String
}

struct NFCResponse: Codable {
    let type: String
    var version: String?
    var transport: String?
    var uid: String?
    var tech: String?
    var records: [NDEFRecordPayload]?
    var raw: String?
    var message: String?
}

struct NDEFRecordPayload: Codable {
    let tnf: UInt8
    let type: String
    let payload: String
    var languageCode: String?
}

// MARK: - BridgeServer

/// Listens on TCP port 5555 (reachable via usbmuxd tunnel or direct Wi-Fi).
/// Accepts one client at a time. Incoming newline-delimited JSON → NFCCommand.
/// Outgoing newline-delimited JSON → NFCResponse.
class BridgeServer: NSObject {

    static let port: UInt16 = 5555

    private var listener: NWListener?
    private var connection: NWConnection?
    private let queue = DispatchQueue(label: "com.nfcbridge.server", qos: .userInitiated)

    /// Called when a command arrives from the Windows client.
    var onCommand: ((NFCCommand) -> Void)?
    /// Called when the connection state changes.
    var onStatusChange: ((String) -> Void)?

    // MARK: Start / Stop

    func start() {
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            listener = try NWListener(using: params, on: NWEndpoint.Port(integerLiteral: Self.port))
        } catch {
            onStatusChange?("Failed to create listener: \(error.localizedDescription)")
            return
        }

        // Advertise via Bonjour for Wi-Fi discovery
        listener?.service = NWListener.Service(type: "_nfcbridge._tcp")

        listener?.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                self?.onStatusChange?("Server listening on port \(Self.port)")
            case .failed(let error):
                self?.onStatusChange?("Server failed: \(error.localizedDescription)")
                self?.restart()
            default:
                break
            }
        }

        listener?.newConnectionHandler = { [weak self] newConn in
            self?.acceptConnection(newConn)
        }

        listener?.start(queue: queue)
    }

    func stop() {
        listener?.cancel()
        connection?.cancel()
        listener = nil
        connection = nil
    }

    private func restart() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            self?.start()
        }
    }

    // MARK: Connection Handling

    private func acceptConnection(_ conn: NWConnection) {
        // Drop existing connection if any
        connection?.cancel()
        connection = conn

        conn.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                self?.onStatusChange?("Client connected")
                self?.sendResponse(NFCResponse(type: "ready", version: "1.0", transport: "usb"))
                self?.receiveLoop(conn)
            case .failed, .cancelled:
                self?.onStatusChange?("Client disconnected")
                self?.connection = nil
            default:
                break
            }
        }
        conn.start(queue: queue)
    }

    // MARK: Receive Loop

    private func receiveLoop(_ conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, isComplete, error in
            if let data = data, !data.isEmpty {
                // Split on newlines — one message per line
                let text = String(decoding: data, as: UTF8.self)
                for line in text.components(separatedBy: "\n") {
                    let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { continue }
                    if let cmd = try? JSONDecoder().decode(NFCCommand.self, from: Data(trimmed.utf8)) {
                        self?.onCommand?(cmd)
                    }
                }
            }
            if let error = error {
                self?.onStatusChange?("Receive error: \(error.localizedDescription)")
                return
            }
            if !isComplete {
                self?.receiveLoop(conn)
            }
        }
    }

    // MARK: Send

    func sendResponse(_ response: NFCResponse) {
        guard let conn = connection else { return }
        guard var data = try? JSONEncoder().encode(response) else { return }
        data.append(contentsOf: [UInt8(ascii: "\n")])
        conn.send(content: data, completion: .idempotent)
    }

    func sendError(_ message: String) {
        sendResponse(NFCResponse(type: "error", message: message))
    }
}
