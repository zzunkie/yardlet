import Crypto
import Foundation
import YardletRemote

struct LineEndRewrites: Sendable {
    let blobs: [[UInt8]: String]

    private static let largestFile = 32 * 1024 * 1024
    private static let modified = " M "

    init?(status: String, diff: String) {
        guard !status.isEmpty, status.hasSuffix("\0"), diff.hasSuffix("\0") else { return nil }
        let plain = Self.plainFiles(in: diff)
        var blobs: [[UInt8]: String] = [:]
        for entry in status.split(separator: "\0") {
            guard entry.hasPrefix(Self.modified) else { return nil }
            let path = Array(entry.dropFirst(Self.modified.count).utf8)
            guard let blob = plain[path] else { return nil }
            blobs[path] = blob
        }
        self.blobs = blobs
    }

    func holds(in root: URL) async -> Bool {
        for (path, blob) in blobs {
            let file = root.appending(path: String(decoding: path, as: UTF8.self))
            guard !Task.isCancelled,
                  let values = try? file.fileValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true,
                  let size = values.fileSize, size <= Self.largestFile,
                  let data = try? Data(contentsOf: file),
                  Self.blob(ofLineFeedsIn: data, like: blob) == blob else { return false }
        }
        return true
    }

    static func entries(in status: String) -> [Substring] {
        var entries: [Substring] = [], isOldName = false
        for field in status.split(separator: "\0") {
            if isOldName { isOldName = false; continue }
            entries.append(field)
            isOldName = field.prefix(2).contains { $0 == "R" || $0 == "C" }
        }
        return entries
    }

    static func modifiedPaths(among entries: [Substring]) -> Set<[UInt8]> {
        Set(entries.filter { $0.hasPrefix(modified) }.map { Array($0.dropFirst(modified.count).utf8) })
    }

    static func blob(ofLineFeedsIn data: Data, like other: String) -> String? {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(data.count)
        for byte in data {
            if byte == 0x0A, bytes.last == 0x0D { bytes.removeLast() }
            bytes.append(byte)
        }
        let object = Data("blob \(bytes.count)\0".utf8) + bytes
        switch other.utf8.count {
        case 40: return hex(Insecure.SHA1.hash(data: object))
        case 64: return hex(SHA256.hash(data: object))
        default: return nil
        }
    }

    private static func hex(_ digest: some Sequence<UInt8>) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func plainFiles(in diff: String) -> [[UInt8]: String] {
        let fields = diff.split(separator: "\0", omittingEmptySubsequences: false)
        var files: [[UInt8]: String] = [:]
        for index in stride(from: 0, to: fields.count - 1, by: 2) {
            let facts = fields[index].split(separator: " ")
            guard facts.count == 5, facts[4] == "M", facts[0] == ":" + facts[1],
                  facts[1] == "100644" || facts[1] == "100755" else { continue }
            files[Array(fields[index + 1].utf8)] = String(facts[2])
        }
        return files
    }
}
