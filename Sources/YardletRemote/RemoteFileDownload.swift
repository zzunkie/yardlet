import Foundation

public enum RemoteFileDownload {
    public enum Failure: Error, Equatable, Sendable {
        case refused(RemoteError?)
        case tooLarge
        case changing
        case notConnected
        case unwritable
        case cancelled
    }

    public struct File: Equatable, Sendable {
        public var url: URL
        public var path: String
        public var name: String
        public var mediaType: String
        public var size: Int
        public var modifiedAt: Int64?
    }

    public struct Progress: Equatable, Sendable {
        public var name: String
        public var received: Int
        public var size: Int
    }

    static let maxRestarts = 3
    static let maxRateLimitedWaits = 20
    static let maxDrops = 3

    @concurrent
    public static func read(into folder: URL, pause: Duration = .seconds(1),
                            through read: @Sendable (_ offset: Int) async -> RemoteResponse,
                            reconnected: @Sendable () async -> Bool,
                            progress: @Sendable (Progress) async -> Void = { _ in }) async -> Result<File, Failure> {
        var handle: FileHandle?
        var target: URL?
        var done = false
        defer {
            try? handle?.close()
            if !done { try? FileManager.default.removeItem(at: folder) }
        }
        var first: RemoteResponse?
        var offset = 0
        var restarts = 0
        var waits = 0
        var drops = 0
        while true {
            if Task.isCancelled { return .failure(.cancelled) }
            let part = await read(offset)
            if Task.isCancelled { return .failure(.cancelled) }
            guard part.ok else {
                switch part.error?.code {
                case .unavailable?:
                    drops += 1
                    guard first != nil, drops <= maxDrops, await reconnected() else { return .failure(.notConnected) }
                case .rateLimited? where waits < maxRateLimitedWaits:
                    waits += 1
                    try? await Task.sleep(for: pause)
                case .tooLarge?:
                    return .failure(.tooLarge)
                default:
                    return .failure(.refused(part.error))
                }
                continue
            }
            waits = 0
            guard let size = part.size, let data = part.data, part.offset == offset, offset + data.count <= size else {
                return .failure(.refused(nil))
            }
            guard size <= RemoteProtocol.maxReadFileBytes else { return .failure(.tooLarge) }
            if let base = first, size != base.size || part.modifiedAt != base.modifiedAt {
                restarts += 1
                guard restarts <= maxRestarts else { return .failure(.changing) }
                first = nil
                offset = 0
                do { try handle?.truncate(atOffset: 0) } catch { return .failure(.unwritable) }
                continue
            }
            if first == nil { first = part }
            if handle == nil {
                let url = folder.appending(path: safeName(part.name ?? ""))
                do {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    guard FileManager.default.createFile(atPath: url.path(percentEncoded: false), contents: nil) else {
                        return .failure(.unwritable)
                    }
                    handle = try FileHandle(forWritingTo: url)
                } catch {
                    return .failure(.unwritable)
                }
                target = url
            }
            do {
                try handle?.seek(toOffset: UInt64(offset))
                try handle?.write(contentsOf: data)
            } catch {
                return .failure(.unwritable)
            }
            offset += data.count
            await progress(Progress(name: visible(first?.name ?? ""), received: offset, size: size))
            if offset >= size { break }
            if data.isEmpty { return .failure(.refused(nil)) }
        }
        guard let first, let target else { return .failure(.refused(nil)) }
        done = true
        return .success(File(url: target, path: first.path ?? "", name: first.name.map(visible) ?? target.lastPathComponent,
                             mediaType: first.mediaType ?? "application/octet-stream", size: first.size ?? offset,
                             modifiedAt: first.modifiedAt))
    }

    public static func visible(_ name: String) -> String {
        let scalars = Array(name.unicodeScalars)
        guard scalars.contains(where: isHidden) else { return name }
        func isPicture(_ index: Int) -> Bool {
            guard scalars.indices.contains(index) else { return false }
            let scalar = scalars[index]
            return scalar.value > 0xFF && (scalar.properties.isEmoji || scalar.value == 0xFE0F)
        }
        var shown = String.UnicodeScalarView()
        for (index, scalar) in scalars.enumerated()
        where !isHidden(scalar) || (scalar.value == 0x200D && isPicture(index - 1) && isPicture(index + 1)) {
            shown.append(scalar)
        }
        return String(shown)
    }

    private static func isHidden(_ scalar: Unicode.Scalar) -> Bool {
        [.control, .format, .lineSeparator, .paragraphSeparator].contains(scalar.properties.generalCategory)
    }

    public static func safeName(_ name: String, longest: Int = maxNameBytes) -> String {
        let cleaned = String(visible(name.precomposedStringWithCanonicalMapping).unicodeScalars.filter { $0 != "/" && $0 != "\\" })
            .trimmingCharacters(in: .whitespaces)
        if cleaned.isEmpty || cleaned == "." || cleaned == ".." { return "file" }
        guard cleaned.utf8.count > maxNameBytes || cleaned.utf16.count > longest else { return cleaned }
        let ext = (cleaned as NSString).pathExtension
        let suffix = !ext.isEmpty && ext.count <= 16 ? "." + ext : ""
        var stem = ""
        for character in cleaned.dropLast(suffix.count) {
            let longer = stem + String(character) + suffix
            guard longer.utf8.count <= maxNameBytes, longer.utf16.count <= longest else { break }
            stem.append(character)
        }
        let trimmed = stem.trimmingCharacters(in: .whitespaces)
        return (trimmed.isEmpty ? "file" : trimmed) + suffix
    }

    public static let maxNameBytes = 200
}
