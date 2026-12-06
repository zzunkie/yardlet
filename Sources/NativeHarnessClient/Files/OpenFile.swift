import Foundation

struct OpenFile {
    let handle: FileHandle
    let identity: ClaudeTranscriptWindow.FileIdentity
    let size: Int64

    func lines(from start: Int64, to end: Int64) throws -> (data: Data, start: Int64) {
        guard start < end else { return (Data(), end) }
        let data = try read(Int(end - start), at: start)
        guard start > 0 else { return (data, 0) }
        guard let newline = data.firstIndex(of: 10) else { return (Data(), end) }
        return (Data(data[(newline + 1)...]), start + Int64(newline - data.startIndex) + 1)
    }

    func line(at offset: Int64, length: Int) throws -> Data? {
        let data = try read(length, at: offset)
        return data.count == length ? data : nil
    }

    func read(_ count: Int, at offset: Int64) throws -> Data {
        try autoreleasepool {
            try handle.seek(toOffset: UInt64(offset))
            return try handle.read(upToCount: count) ?? Data()
        }
    }
}

extension ScopedFiles {
    func data(_ path: [String], maximumBytes: Int, tail: Bool) throws -> (data: Data, truncated: Bool)? {
        guard let file = openRegularFile(path) else { return nil }
        let offset = max(0, file.size - Int64(maximumBytes))
        if offset > 0 && !tail { return nil }
        var data = try file.read(maximumBytes, at: offset)
        if offset > 0 {
            guard let newline = data.firstIndex(of: 10) else { return (Data(), true) }
            data = Data(data.suffix(from: data.index(after: newline)))
        }
        return (data, offset > 0)
    }
}
