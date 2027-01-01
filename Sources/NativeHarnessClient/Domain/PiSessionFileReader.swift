import Foundation

enum PiSessionFileReader {
    private static let namespace = UUID(uuidString: "3B7F0C1E-8A42-4D6B-9E15-6C2A9D4F7E80")!
    static let maximumBytes = 32 * 1024 * 1024

    static func isSessionFile(_ path: String) -> Bool {
        guard PathRules.current.isAbsolute(path), URL(filePath: path).pathExtension == "jsonl",
              let attributes = try? FileManager.default.attributesOfItem(atPath: path) else { return false }
        return attributes[.type] as? FileAttributeType == .typeRegular
    }

    static func read(sessionFile: URL) throws -> [TranscriptEntry] {
        guard isSessionFile(sessionFile.path(percentEncoded: false)) else { throw CocoaError(.fileReadNoSuchFile) }
        let handle = try FileHandle(forReadingFrom: sessionFile)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        let start = size > UInt64(maximumBytes) ? size - UInt64(maximumBytes) : 0
        try handle.seek(toOffset: start)
        var data = try handle.readToEnd() ?? Data()
        if start > 0, let newline = data.firstIndex(of: 0x0A) { data = Data(data[data.index(after: newline)...]) }
        return entries(jsonl: data)
    }

    static func entries(jsonl: Data) -> [TranscriptEntry] {
        var byID: [String: JSONValue] = [:]
        var lastID: String?
        for raw in jsonl.split(separator: 0x0A, omittingEmptySubsequences: true) {
            guard let value = try? JSONDecoder().decode(JSONValue.self, from: Data(raw)),
                  value["type"]?.stringValue != "session", let id = value["id"]?.stringValue else { continue }
            byID[id] = value
            lastID = id
        }
        var chain: [JSONValue] = []
        var seen: Set<String> = []
        var cursor = lastID
        while let id = cursor, seen.insert(id).inserted, let value = byID[id] {
            chain.append(value)
            cursor = value["parentId"]?.stringValue
        }
        return chain.reversed().flatMap { entries(from: $0) }
    }

    private static func entries(from value: JSONValue) -> [TranscriptEntry] {
        guard value["type"]?.stringValue == "message", let message = value["message"],
              let id = value["id"]?.stringValue else { return [] }
        let at = value["timestamp"]?.stringValue.flatMap { try? Date($0, strategy: .iso8601) }
            ?? TranscriptEntry.unrecordedTime
        let entryID = { (suffix: String) in NameBasedUUID.make(namespace: namespace, name: "\(id)|\(suffix)") }
        switch message["role"]?.stringValue {
        case "user":
            let text = message["content"]?.stringValue ?? texts(of: message["content"], type: "text", key: "text")
            guard !text.isEmpty else { return [] }
            return [TranscriptEntry(id: entryID("user"), createdAt: at, content: .user(text: text))]
        case "assistant":
            var result: [TranscriptEntry] = []
            let thinking = texts(of: message["content"], type: "thinking", key: "thinking")
            if !thinking.isEmpty {
                result.append(TranscriptEntry(id: entryID("thinking"), createdAt: at,
                                              content: .reasoning(text: thinking, isStreaming: false)))
            }
            let text = texts(of: message["content"], type: "text", key: "text")
            if !text.isEmpty {
                result.append(TranscriptEntry(id: entryID("text"), createdAt: at,
                                              content: .assistant(text: text, isStreaming: false)))
            }
            return result
        default:
            return []
        }
    }

    private static func texts(of content: JSONValue?, type: String, key: String) -> String {
        (content?.arrayValue ?? []).compactMap { block in
            block["type"]?.stringValue == type ? block[key]?.stringValue : nil
        }.joined(separator: "\n")
    }
}
