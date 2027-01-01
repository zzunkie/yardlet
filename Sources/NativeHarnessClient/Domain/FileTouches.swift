import Foundation

enum FileTouchKind: String, Codable, Equatable, Sendable {
    case edit
    case read
}

struct FileTouch: Codable, Equatable, Sendable {
    let path: String
    let kind: FileTouchKind
    let at: Date
    let callID: String
}

struct FileTouchMark: Codable, Equatable, Sendable {
    let at: Date
    let callID: String
}

struct FileTouchMarks: Codable, Equatable, Sendable {
    var edit: FileTouchMark?
    var read: FileTouchMark?

    mutating func record(_ kind: FileTouchKind, _ mark: FileTouchMark) {
        switch kind {
        case .edit: if edit.map({ $0.at <= mark.at }) ?? true { edit = mark }
        case .read: if read.map({ $0.at <= mark.at }) ?? true { read = mark }
        }
    }
}

struct ClaudeFileTouchCursor: Codable, Equatable, Sendable {
    let providerSessionID: String
    let device: Int64
    let inode: UInt64
    let offset: Int64
    var path: [String]? = nil
}

struct FileTouches: Codable, Equatable, Sendable {
    static let openCallLimit = 256

    var files: [String: FileTouchMarks] = [:]
    var openCalls: [String: FileTouch] = [:]
    var claudeScan: ClaudeFileTouchCursor?

    mutating func record(_ touch: FileTouch) {
        files[touch.path, default: FileTouchMarks()].record(touch.kind, FileTouchMark(at: touch.at, callID: touch.callID))
    }

    mutating func keep(_ former: FileTouches) {
        for (path, marks) in former.files {
            if let edit = marks.edit { files[path, default: FileTouchMarks()].record(.edit, edit) }
            if let read = marks.read { files[path, default: FileTouchMarks()].record(.read, read) }
        }
    }

    mutating func open(_ touch: FileTouch) {
        openCalls[touch.callID] = touch
        guard openCalls.count > Self.openCallLimit,
              let oldest = openCalls.values.min(by: { $0.at < $1.at }) else { return }
        openCalls.removeValue(forKey: oldest.callID)
    }

    mutating func close(_ callID: String, failed: Bool) {
        guard let touch = openCalls.removeValue(forKey: callID) else { return }
        if !failed { record(touch) }
    }

    var marksWithOpenCalls: [String: FileTouchMarks] {
        var marks = files
        for touch in openCalls.values {
            marks[touch.path, default: FileTouchMarks()].record(touch.kind, FileTouchMark(at: touch.at, callID: touch.callID))
        }
        return marks
    }
}

enum ClaudeFileTouchScanner {
    static let chunkBytes = 1 << 20

    static let editTools: Set<String> = ["Edit", "MultiEdit", "Write", "NotebookEdit"]
    static let readTools: Set<String> = ["Read"]

    static func scan(
        providerSessionID: String, device: Int64, inode: UInt64, size: Int64, previous: FileTouches,
        read: (_ offset: Int64, _ count: Int) throws -> Data
    ) throws -> FileTouches {
        var touches = previous
        var position: Int64 = 0
        if let cursor = previous.claudeScan, cursor.providerSessionID == providerSessionID,
           cursor.device == device, cursor.inode == inode, cursor.offset <= size {
            position = cursor.offset
        } else {
            touches = FileTouches()
        }
        var scannedThrough = position
        var carry = Data()
        while position < size {
            let count = Int(min(Int64(chunkBytes), size - position))
            let bytes = try read(position, count)
            guard !bytes.isEmpty else { break }
            position += Int64(bytes.count)
            carry.append(bytes)
            guard let lastNewline = carry.lastIndex(of: 10) else { continue }
            let whole = carry[carry.startIndex...lastNewline]
            readLines(whole, into: &touches)
            scannedThrough += Int64(whole.count)
            carry = Data(carry[(lastNewline + 1)...])
        }
        touches.claudeScan = ClaudeFileTouchCursor(providerSessionID: providerSessionID, device: device,
                                                   inode: inode, offset: scannedThrough)
        return touches
    }

    private static let callMarker = Data(#""type":"tool_use""#.utf8)
    private static let resultMarker = Data(#""tool_use_id":""#.utf8)
    private static let failureMarker = Data(#""is_error":true"#.utf8)

    static func readLines(_ data: Data, into touches: inout FileTouches) {
        var start = data.startIndex
        while start < data.endIndex {
            let end = data[start...].firstIndex(of: 10) ?? data.endIndex
            let line = data[start..<end]
            start = end < data.endIndex ? data.index(after: end) : end
            if line.range(of: callMarker) != nil {
                for touch in calls(in: line) { touches.open(touch) }
            }
            guard !touches.openCalls.isEmpty else { continue }
            let named = resultIDs(in: line).filter { touches.openCalls[$0] != nil }
            guard !named.isEmpty else { continue }
            let failed = line.range(of: failureMarker) == nil ? [] : failedCalls(in: line)
            for id in named { touches.close(id, failed: failed.contains(id)) }
        }
    }

    private static func resultIDs(in line: Data) -> [String] {
        var ids: [String] = []
        var searchStart = line.startIndex
        while let marker = line.range(of: resultMarker, in: searchStart..<line.endIndex) {
            guard let close = line[marker.upperBound...].firstIndex(of: 34) else { break }
            ids.append(String(decoding: line[marker.upperBound..<close], as: UTF8.self))
            searchStart = close
        }
        return ids
    }

    private static func calls(in line: Data) -> [FileTouch] {
        guard let record = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              record["type"] as? String == "assistant", record["isSidechain"] as? Bool != true,
              let content = (record["message"] as? [String: Any])?["content"] as? [[String: Any]] else { return [] }
        let at = (record["timestamp"] as? String).flatMap(ClaudeSubagentTranscriptReader.timestamp) ?? Date(timeIntervalSince1970: 0)
        return content.compactMap { block in
            guard block["type"] as? String == "tool_use", let id = block["id"] as? String,
                  let name = block["name"] as? String, let input = block["input"] as? [String: Any] else { return nil }
            let kind: FileTouchKind
            if editTools.contains(name) { kind = .edit } else if readTools.contains(name) { kind = .read } else { return nil }
            guard let named = (input["file_path"] ?? input["notebook_path"]) as? String else { return nil }
            let path = WorkspaceFileLocation.namedByAgent(named)
            guard PathRules.current.isAbsolute(path) else { return nil }
            return FileTouch(path: path, kind: kind, at: at, callID: id)
        }
    }

    private static func failedCalls(in line: Data) -> Set<String> {
        guard let record = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let content = (record["message"] as? [String: Any])?["content"] as? [[String: Any]] else { return [] }
        return Set(content.compactMap { block in
            block["type"] as? String == "tool_result" && block["is_error"] as? Bool == true
                ? block["tool_use_id"] as? String : nil
        })
    }
}
