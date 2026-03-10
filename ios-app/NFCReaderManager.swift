import Foundation
import CoreNFC

// MARK: - NFCReaderManager

/// Wraps CoreNFC. Call `startScan()` to trigger a single scan or `startLoopScan()` for continuous.
/// Results are delivered via `onTagRead` callback.
class NFCReaderManager: NSObject {

    var onTagRead: ((NFCResponse) -> Void)?
    var onError: ((String) -> Void)?

    private var session: NFCTagReaderSession?
    private var ndefSession: NFCNDEFReaderSession?
    private var looping = false

    // MARK: Public API

    func startScan(loop: Bool = false) {
        guard NFCTagReaderSession.readingAvailable else {
            onError?("NFC not available on this device")
            return
        }
        looping = loop
        beginTagSession()
    }

    func stopScan() {
        looping = false
        session?.invalidate()
        ndefSession?.invalidate()
        session = nil
        ndefSession = nil
    }

    // MARK: Private

    private func beginTagSession() {
        // Use NFCTagReaderSession for raw UID access + NDEF
        session = NFCTagReaderSession(
            pollingOption: [.iso14443, .iso15693, .iso18092],
            delegate: self,
            queue: DispatchQueue(label: "com.nfcbridge.nfc")
        )
        session?.alertMessage = "Hold iPhone near NFC tag"
        session?.begin()
    }

    /// Build a hex UID string from bytes
    private func uidString(from bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02X", $0) }.joined(separator: ":")
    }
}

// MARK: - NFCTagReaderSessionDelegate

extension NFCReaderManager: NFCTagReaderSessionDelegate {

    func tagReaderSessionDidBecomeActive(_ session: NFCTagReaderSession) {}

    func tagReaderSession(_ session: NFCTagReaderSession, didInvalidateWithError error: Error) {
        let nfcError = error as? NFCReaderError
        // Code 200 = user cancelled — not a real error
        if nfcError?.code != .readerSessionInvalidationErrorUserCanceled &&
           nfcError?.code != .readerSessionInvalidationErrorSessionTimeout {
            onError?(error.localizedDescription)
        }
        if looping {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.beginTagSession()
            }
        }
    }

    func tagReaderSession(_ session: NFCTagReaderSession, didDetect tags: [NFCTag]) {
        guard let firstTag = tags.first else { return }

        session.connect(to: firstTag) { [weak self] error in
            guard let self = self else { return }
            if let error = error {
                session.invalidate(errorMessage: "Connection failed")
                self.onError?(error.localizedDescription)
                return
            }

            switch firstTag {
            case .iso7816(let tag):
                self.handleISO7816(tag: tag, session: session)
            case .iso15693(let tag):
                self.handleISO15693(tag: tag, session: session)
            case .feliCa(let tag):
                self.handleFeliCa(tag: tag, session: session)
            case .miFare(let tag):
                self.handleMiFare(tag: tag, session: session)
            @unknown default:
                session.invalidate(errorMessage: "Unknown tag type")
            }
        }
    }

    // MARK: Tag Type Handlers

    private func handleMiFare(tag: NFCMiFareTag, session: NFCTagReaderSession) {
        let uid = uidString(from: tag.identifier.map { $0 })
        let tech: String
        switch tag.mifareFamily {
        case .ultralight: tech = "MIFARE Ultralight"
        case .plus:       tech = "MIFARE Plus"
        case .desfire:    tech = "MIFARE DESFire"
        default:          tech = "MIFARE"
        }

        // Try to read NDEF on top
        tag.queryNDEFStatus { [weak self] status, capacity, error in
            guard let self = self else { return }
            if status == .notSupported || error != nil {
                let response = NFCResponse(type: "tag", uid: uid, tech: tech, records: [], raw: uid)
                self.onTagRead?(response)
                session.alertMessage = "Tag read!"
                session.invalidate()
                return
            }
            tag.readNDEF { message, error in
                let records = message.map { self.parseNDEF($0) } ?? []
                let response = NFCResponse(type: "tag", uid: uid, tech: tech, records: records, raw: uid)
                self.onTagRead?(response)
                session.alertMessage = "Tag read!"
                session.invalidate()
            }
        }
    }

    private func handleISO7816(tag: NFCISO7816Tag, session: NFCTagReaderSession) {
        let uid = uidString(from: tag.identifier.map { $0 })
        tag.queryNDEFStatus { [weak self] status, _, error in
            guard let self = self else { return }
            if status == .notSupported || error != nil {
                let response = NFCResponse(type: "tag", uid: uid, tech: "ISO14443-4A", records: [], raw: uid)
                self.onTagRead?(response)
                session.invalidate()
                return
            }
            tag.readNDEF { message, error in
                let records = message.map { self.parseNDEF($0) } ?? []
                let response = NFCResponse(type: "tag", uid: uid, tech: "ISO14443-4A/NDEF", records: records, raw: uid)
                self.onTagRead?(response)
                session.alertMessage = "Tag read!"
                session.invalidate()
            }
        }
    }

    private func handleISO15693(tag: NFCISO15693Tag, session: NFCTagReaderSession) {
        let uid = uidString(from: tag.identifier.reversed())
        let response = NFCResponse(type: "tag", uid: uid, tech: "ISO15693", records: [], raw: uid)
        onTagRead?(response)
        session.alertMessage = "Tag read!"
        session.invalidate()
    }

    private func handleFeliCa(tag: NFCFeliCaTag, session: NFCTagReaderSession) {
        let uid = uidString(from: tag.currentIDm.map { $0 })
        let response = NFCResponse(type: "tag", uid: uid, tech: "FeliCa", records: [], raw: uid)
        onTagRead?(response)
        session.alertMessage = "Tag read!"
        session.invalidate()
    }

    // MARK: NDEF Parsing

    private func parseNDEF(_ message: NFCNDEFMessage) -> [NDEFRecordPayload] {
        message.records.map { record in
            let typeStr = String(data: record.type, encoding: .utf8) ?? ""
            var payload = ""
            var langCode: String? = nil

            // TNF 1 = Well Known
            if record.typeNameFormat == .nfcWellKnown && typeStr == "T" {
                // Text record: first byte = lang code length
                if let bytes = record.payload.first.map({ Int($0 & 0x3F) }),
                   record.payload.count > bytes + 1 {
                    let langData = record.payload.subdata(in: 1..<(1 + bytes))
                    let payloadData = record.payload.subdata(in: (1 + bytes)...)
                    langCode = String(data: langData, encoding: .utf8)
                    payload = String(data: payloadData, encoding: .utf8) ?? ""
                }
            } else if record.typeNameFormat == .nfcWellKnown && typeStr == "U" {
                // URI record
                let prefixes = ["", "http://www.", "https://www.", "http://", "https://",
                                "tel:", "mailto:", "ftp://anonymous:anonymous@", "ftp://ftp.",
                                "ftps://", "sftp://", "smb://", "nfs://", "ftp://", "dav://",
                                "news:", "telnet://", "imap:", "rtsp://", "urn:", "pop:",
                                "sip:", "sips:", "tftp:", "btspp://", "btl2cap://", "btgoep://",
                                "tcpobex://", "irdaobex://", "file://", "urn:epc:id:",
                                "urn:epc:tag:", "urn:epc:pat:", "urn:epc:raw:", "urn:epc:",
                                "urn:nfc:"]
                if let first = record.payload.first, Int(first) < prefixes.count {
                    let prefix = prefixes[Int(first)]
                    let rest = String(data: record.payload.dropFirst(), encoding: .utf8) ?? ""
                    payload = prefix + rest
                }
            } else {
                payload = String(data: record.payload, encoding: .utf8)
                    ?? record.payload.map { String(format: "%02X", $0) }.joined(separator: " ")
            }

            return NDEFRecordPayload(
                tnf: record.typeNameFormat.rawValue,
                type: typeStr,
                payload: payload,
                languageCode: langCode
            )
        }
    }
}
