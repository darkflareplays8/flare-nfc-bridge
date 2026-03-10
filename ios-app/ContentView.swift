import SwiftUI

struct ContentView: View {

    @StateObject private var vm = BridgeViewModel()

    var body: some View {
        ZStack {
            // Background
            LinearGradient(
                colors: [Color(hex: "0A0A0F"), Color(hex: "12121A")],
                startPoint: .top, endPoint: .bottom
            )
            .ignoresSafeArea()

            VStack(spacing: 0) {
                // Header
                headerView

                Divider().background(Color.white.opacity(0.07))

                // Status card
                statusCard
                    .padding(.horizontal, 20)
                    .padding(.top, 24)

                // Tag history
                if !vm.tagHistory.isEmpty {
                    tagHistoryList
                        .padding(.top, 16)
                }

                Spacer()

                // Footer log
                footerLog
            }
        }
        .onAppear { vm.startServer() }
    }

    // MARK: Header

    var headerView: some View {
        HStack {
            Image(systemName: "dot.radiowaves.left.and.right")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(LinearGradient(
                    colors: [.orange, .red],
                    startPoint: .leading, endPoint: .trailing
                ))

            Text("NFC Bridge")
                .font(.system(size: 20, weight: .bold, design: .rounded))
                .foregroundColor(.white)

            Spacer()

            // Connection indicator
            HStack(spacing: 6) {
                Circle()
                    .fill(vm.isConnected ? Color.green : Color.orange.opacity(0.8))
                    .frame(width: 8, height: 8)
                    .overlay(
                        Circle()
                            .stroke(vm.isConnected ? Color.green.opacity(0.4) : Color.orange.opacity(0.3), lineWidth: 4)
                            .scaleEffect(vm.isConnected ? 1.6 : 1)
                            .animation(.easeInOut(duration: 1).repeatForever(), value: vm.isConnected)
                    )
                Text(vm.isConnected ? "Connected" : "Waiting")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.white.opacity(0.6))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.white.opacity(0.06))
            .cornerRadius(20)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
    }

    // MARK: Status Card

    var statusCard: some View {
        VStack(spacing: 16) {
            // NFC icon with scanning animation
            ZStack {
                Circle()
                    .fill(LinearGradient(
                        colors: [Color.orange.opacity(0.15), Color.red.opacity(0.08)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    ))
                    .frame(width: 90, height: 90)

                if vm.isScanning {
                    // Ripple rings
                    ForEach(0..<3, id: \.self) { i in
                        Circle()
                            .stroke(Color.orange.opacity(0.3 - Double(i) * 0.08), lineWidth: 1.5)
                            .frame(width: CGFloat(90 + i * 28), height: CGFloat(90 + i * 28))
                            .scaleEffect(vm.rippleScale)
                            .opacity(vm.rippleOpacity)
                            .animation(
                                .easeOut(duration: 1.4).repeatForever(autoreverses: false)
                                .delay(Double(i) * 0.4),
                                value: vm.rippleScale
                            )
                    }
                }

                Image(systemName: "wave.3.forward.circle.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(LinearGradient(
                        colors: [.orange, .red],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    ))
            }
            .frame(height: 120)

            Text(vm.statusMessage)
                .font(.system(size: 15, weight: .medium, design: .rounded))
                .foregroundColor(.white.opacity(0.75))
                .multilineTextAlignment(.center)
                .animation(.easeInOut, value: vm.statusMessage)

            // Transport badge
            if vm.isConnected {
                HStack(spacing: 6) {
                    Image(systemName: vm.transport == "usb" ? "cable.connector" : "wifi")
                        .font(.system(size: 11))
                    Text(vm.transport == "usb" ? "USB (usbmuxd)" : "Wi-Fi")
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundColor(.orange)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(Color.orange.opacity(0.12))
                .overlay(
                    RoundedRectangle(cornerRadius: 20)
                        .strokeBorder(
                            LinearGradient(colors: [.orange, .red], startPoint: .leading, endPoint: .trailing),
                            lineWidth: 1
                        )
                )
                .cornerRadius(20)
            }
        }
        .padding(24)
        .background(Color.white.opacity(0.04))
        .overlay(
            RoundedRectangle(cornerRadius: 20)
                .strokeBorder(Color.white.opacity(0.07), lineWidth: 1)
        )
        .cornerRadius(20)
    }

    // MARK: Tag History

    var tagHistoryList: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Recent Tags")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.white.opacity(0.4))
                .padding(.horizontal, 20)

            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(vm.tagHistory.reversed()) { tag in
                        TagRowView(tag: tag)
                    }
                }
                .padding(.horizontal, 20)
            }
            .frame(maxHeight: 240)
        }
    }

    // MARK: Footer Log

    var footerLog: some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider().background(Color.white.opacity(0.07))
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(vm.logs.indices, id: \.self) { i in
                            Text(vm.logs[i])
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(.green.opacity(0.7))
                                .id(i)
                        }
                    }
                    .padding(12)
                }
                .frame(height: 90)
                .onChange(of: vm.logs.count) { _ in
                    proxy.scrollTo(vm.logs.count - 1)
                }
            }
            .background(Color.black.opacity(0.4))
        }
    }
}

// MARK: - TagRowView

struct TagRowView: View {
    let tag: TagRecord

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundColor(.green)
                .font(.system(size: 18))

            VStack(alignment: .leading, spacing: 3) {
                Text(tag.uid)
                    .font(.system(size: 14, weight: .semibold, design: .monospaced))
                    .foregroundColor(.white)

                HStack(spacing: 8) {
                    Text(tag.tech)
                        .font(.system(size: 11))
                        .foregroundColor(.orange)
                    if let payload = tag.firstPayload {
                        Text(payload)
                            .font(.system(size: 11))
                            .foregroundColor(.white.opacity(0.5))
                            .lineLimit(1)
                    }
                }
            }

            Spacer()

            Text(tag.timeString)
                .font(.system(size: 10))
                .foregroundColor(.white.opacity(0.3))
        }
        .padding(12)
        .background(Color.white.opacity(0.04))
        .cornerRadius(12)
    }
}

// MARK: - TagRecord

struct TagRecord: Identifiable {
    let id = UUID()
    let uid: String
    let tech: String
    let records: [NDEFRecordPayload]
    let timestamp: Date

    var firstPayload: String? { records.first?.payload }
    var timeString: String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f.string(from: timestamp)
    }
}

// MARK: - BridgeViewModel

class BridgeViewModel: ObservableObject {
    @Published var isConnected = false
    @Published var isScanning = false
    @Published var statusMessage = "Starting server…"
    @Published var transport = "wifi"
    @Published var tagHistory: [TagRecord] = []
    @Published var logs: [String] = []
    @Published var rippleScale: CGFloat = 1.0
    @Published var rippleOpacity: Double = 0.6

    private let server = BridgeServer()
    private let nfc = NFCReaderManager()

    func startServer() {
        nfc.onTagRead = { [weak self] response in
            DispatchQueue.main.async {
                self?.handleTagRead(response)
            }
        }
        nfc.onError = { [weak self] msg in
            DispatchQueue.main.async {
                self?.log("NFC error: \(msg)")
                self?.server.sendError(msg)
                self?.isScanning = false
                self?.statusMessage = "NFC error: \(msg)"
            }
        }

        server.onCommand = { [weak self] cmd in
            DispatchQueue.main.async {
                self?.handleCommand(cmd)
            }
        }
        server.onStatusChange = { [weak self] status in
            DispatchQueue.main.async {
                self?.log(status)
                if status.contains("connected") {
                    self?.isConnected = true
                    self?.statusMessage = "Windows connected — awaiting command"
                } else if status.contains("disconnected") {
                    self?.isConnected = false
                    self?.isScanning = false
                    self?.statusMessage = "Waiting for connection…"
                }
            }
        }

        server.start()
        statusMessage = "Server running on port \(BridgeServer.port)"
        log("Server started on :\(BridgeServer.port)")
    }

    private func handleCommand(_ cmd: NFCCommand) {
        log("← cmd: \(cmd.cmd)")
        switch cmd.cmd {
        case "scan":
            startNFCScan(loop: false)
        case "scan_loop":
            startNFCScan(loop: true)
        case "stop":
            nfc.stopScan()
            isScanning = false
            statusMessage = "Scan stopped"
        case "ping":
            server.sendResponse(NFCResponse(type: "pong"))
        default:
            log("Unknown command: \(cmd.cmd)")
        }
    }

    private func startNFCScan(loop: Bool) {
        isScanning = true
        statusMessage = loop ? "Continuous scan — hold tag to iPhone" : "Hold iPhone near NFC tag…"
        rippleScale = 1.5
        rippleOpacity = 0
        nfc.startScan(loop: loop)
        server.sendResponse(NFCResponse(type: "scanning"))
    }

    private func handleTagRead(_ response: NFCResponse) {
        isScanning = false
        statusMessage = "Tag read: \(response.uid ?? "?")"
        log("→ tag uid=\(response.uid ?? "?") tech=\(response.tech ?? "?")")
        server.sendResponse(response)

        if let uid = response.uid, let tech = response.tech {
            let record = TagRecord(
                uid: uid,
                tech: tech,
                records: response.records ?? [],
                timestamp: Date()
            )
            tagHistory.append(record)
            if tagHistory.count > 20 { tagHistory.removeFirst() }
        }

        // Reset ripple
        rippleScale = 1.0
        rippleOpacity = 0.6
    }

    func log(_ msg: String) {
        let ts = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        logs.append("[\(ts)] \(msg)")
        if logs.count > 200 { logs.removeFirst() }
    }
}

// MARK: - Color Helper

extension Color {
    init(hex: String) {
        let scanner = Scanner(string: hex)
        var rgb: UInt64 = 0
        scanner.scanHexInt64(&rgb)
        let r = Double((rgb >> 16) & 0xFF) / 255
        let g = Double((rgb >> 8) & 0xFF) / 255
        let b = Double(rgb & 0xFF) / 255
        self.init(red: r, green: g, blue: b)
    }
}
