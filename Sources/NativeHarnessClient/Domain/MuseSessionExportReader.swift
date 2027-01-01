import Foundation

enum MuseSessionExportReader {
    private static let namespace = UUID(uuidString: "9A51D3F2-4C7E-4B08-8E6D-2F1B7C9A0D35")!

    static let maximumExportBytes = 64 << 20

    static func isSessionID(_ sessionID: String) -> Bool {
        !sessionID.isEmpty && !sessionID.hasPrefix("-")
    }

    static func arguments(sessionID: String, output: URL) -> [String] {
        ["export", "--session", sessionID, "--out", output.programPath]
    }

    static func readExport(at url: URL) -> Data? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false)),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber, size.intValue <= maximumExportBytes else { return nil }
        return try? Data(contentsOf: url)
    }

    static func entries(exportJSON data: Data, sessionID: String) -> [TranscriptEntry] {
        guard let document = try? JSONDecoder().decode(JSONValue.self, from: data),
              document["export_schema_version"]?.integerValue == 1 else { return [] }
        var entries: [TranscriptEntry] = []
        for event in document["events"]?.arrayValue ?? [] where event["kind"]?.stringValue == "record" {
            guard let envelope = event["envelope"], envelope["payload_type"]?.stringValue == "runtime.session",
                  envelope["stream"]?["id"]?.stringValue == sessionID,
                  let payload = envelope["payload"], payload["kind"]?.stringValue == "run",
                  let run = payload["event"] else { continue }
            let micros = envelope["recorded_at"]?.integerValue
            let at = micros.map { Date(timeIntervalSince1970: Double($0) / 1_000_000) } ?? TranscriptEntry.unrecordedTime
            let key = envelope["id"]?.stringValue ?? "\(entries.count)"
            switch run["kind"]?.stringValue {
            case "started":
                guard let prompt = run["prompt"]?.stringValue, !prompt.isEmpty else { continue }
                entries.append(TranscriptEntry(id: NameBasedUUID.make(namespace: namespace, name: key), createdAt: at,
                                               content: .user(text: prompt)))
            case "assistant_message_committed":
                guard let text = run["text"]?.stringValue, !text.isEmpty else { continue }
                entries.append(TranscriptEntry(id: NameBasedUUID.make(namespace: namespace, name: key), createdAt: at,
                                               content: .assistant(text: text, isStreaming: false)))
            default:
                continue
            }
        }
        return entries
    }
}
