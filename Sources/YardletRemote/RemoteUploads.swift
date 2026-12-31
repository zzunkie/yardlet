import Foundation

struct RemoteUploadStore {
    struct Upload {
        let deviceID: String
        let name: String
        let mediaType: String?
        let size: Int
        var received: Int
        var lastPartAt: Date
        let folder: URL
        var isClaimed = false

        var isFinished: Bool { received == size }
        var file: URL { folder.appending(path: name) }
        var partial: URL { folder.appending(path: ".part") }
        var taken: URL { folder.appending(path: ".taken") }
    }

    static let idleLimit: TimeInterval = 30 * 60
    static let longestWait: TimeInterval = 6 * 60 * 60
    static let openPerDevice = 4
    static let finishedPerDevice = 2 * RemoteProtocol.maxFiles
    static let diskFloor: Int64 = 2_000_000_000

    let directory: URL
    private(set) var uploads: [String: Upload] = [:]
    private var heardAt: [String: Date] = [:]
    var freeSpace: (URL) -> Int64? = { KeptFile.freeSpace(at: $0) }

    init(directory: URL) {
        self.directory = directory
        let folders = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for folder in folders where !FileManager.default.fileExists(atPath: folder.appending(path: ".taken").path(percentEncoded: false)) {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    static var defaultDirectory: URL {
        FileManager.default.temporaryDirectory.appending(path: "Yardlet Phone Files", directoryHint: .isDirectory)
    }

    mutating func receive(_ part: RemoteUploadPart, from deviceID: String, now: Date) -> Result<Int, RemoteError> {
        guard part.data.count <= RemoteProtocol.maxUploadPartBytes else {
            return .failure(RemoteError(.tooLarge, "A part holds at most 4 MiB"))
        }
        if var upload = uploads[part.uploadID] {
            guard upload.deviceID == deviceID else { return .failure(RemoteError(.notFound)) }
            upload.lastPartAt = now
            heardAt[deviceID] = now
            defer { uploads[part.uploadID] = upload }
            guard part.offset == upload.received, !upload.isFinished else { return .success(upload.received) }
            guard upload.received + part.data.count <= upload.size else {
                return .failure(RemoteError(.badRequest, "The part runs past the file's size"))
            }
            do {
                try append(part.data, to: upload.partial)
                upload.received += part.data.count
                if upload.isFinished { try finish(upload) }
            } catch {
                drop(part.uploadID)
                return .failure(RemoteError(.internal, "The file could not be written"))
            }
            return .success(upload.received)
        }
        guard part.offset == 0 else { return .failure(RemoteError(.notFound, "No such upload, or it expired")) }
        guard let size = part.size, size >= 0, let name = part.name else {
            return .failure(RemoteError(.badRequest, "The first part names the file and its size"))
        }
        guard size <= RemoteProtocol.maxFileBytes else { return .failure(RemoteError(.tooLarge, "A file is at most 500 MiB")) }
        guard part.data.count <= size else { return .failure(RemoteError(.badRequest, "The part runs past the file's size")) }
        let folder = directory.appending(path: part.uploadID, directoryHint: .isDirectory)
        guard !FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)) else {
            return .failure(RemoteError(.badRequest, "That upload ID was used already"))
        }
        let mine = uploads.filter { $0.value.deviceID == deviceID && !$0.value.isClaimed }
        dropStalest(mine.filter { !$0.value.isFinished }, keeping: Self.openPerDevice - 1)
        dropStalest(mine.filter { $0.value.isFinished }, keeping: Self.finishedPerDevice - 1)
        let upload = Upload(deviceID: deviceID, name: Self.safeName(name), mediaType: part.mediaType, size: size,
                            received: part.data.count, lastPartAt: now, folder: folder)
        let owner: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: owner)
        } catch {
            return .failure(RemoteError(.internal, "The folder for files could not be made"))
        }
        let held = uploads.values.reduce(Int64(0)) { $0 + Int64($1.size - $1.received) }
        guard (freeSpace(directory) ?? .max) - held - Int64(size) >= Self.diskFloor else {
            return .failure(RemoteError(.tooLarge, "The Mac's disk would keep less than 2 GB free"))
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: owner)
        } catch {
            return .failure(RemoteError(.internal, "The file could not be written"))
        }
        do {
            try RemotePrivateFile.write(part.data, to: upload.partial)
            if upload.isFinished { try finish(upload) }
        } catch {
            try? FileManager.default.removeItem(at: folder)
            return .failure(RemoteError(.internal, "The file could not be written"))
        }
        uploads[part.uploadID] = upload
        heardAt[deviceID] = now
        return .success(upload.received)
    }

    mutating func claim(_ ids: [String], from deviceID: String) -> Result<[RemoteFile], RemoteError> {
        guard ids.count <= RemoteProtocol.maxFiles else { return .failure(RemoteError(.tooLarge, "At most 20 files")) }
        var files: [RemoteFile] = []
        for id in ids {
            guard let upload = uploads[id.uppercased()], upload.deviceID == deviceID, upload.isFinished else {
                return .failure(RemoteError(.notFound, "An upload is not finished or has expired", reason: .upload))
            }
            guard !upload.isClaimed else { return .failure(RemoteError(.busy, "Another message is sending this file")) }
            files.append(RemoteFile(url: upload.file, name: upload.name, mediaType: upload.mediaType))
        }
        for id in ids { uploads[id.uppercased()]?.isClaimed = true }
        return .success(files)
    }

    mutating func unclaim(_ ids: [String], now: Date) {
        for id in ids.map({ $0.uppercased() }) where uploads[id] != nil {
            uploads[id]?.isClaimed = false
            uploads[id]?.lastPartAt = now
        }
    }

    mutating func release(_ ids: [String]) {
        for id in ids {
            guard let upload = uploads.removeValue(forKey: id.uppercased()) else { continue }
            try? RemotePrivateFile.write(Data(), to: upload.taken)
        }
    }

    private mutating func drop(_ id: String) {
        guard let upload = uploads.removeValue(forKey: id) else { return }
        try? FileManager.default.removeItem(at: upload.folder)
    }

    private mutating func dropStalest(_ candidates: [String: Upload], keeping count: Int) {
        let stalestFirst = candidates.sorted { $0.value.lastPartAt < $1.value.lastPartAt }
        for (id, _) in stalestFirst.dropLast(count) { drop(id) }
    }

    mutating func sweep(now: Date) {
        for (id, upload) in uploads where !upload.isClaimed && isStale(upload, now: now) { drop(id) }
        let devices = Set(uploads.values.map(\.deviceID))
        heardAt = heardAt.filter { devices.contains($0.key) }
    }

    private func isStale(_ upload: Upload, now: Date) -> Bool {
        let wait = now.timeIntervalSince(upload.lastPartAt)
        guard upload.isFinished, wait < Self.longestWait, let heard = heardAt[upload.deviceID] else {
            return wait >= Self.idleLimit
        }
        return now.timeIntervalSince(max(heard, upload.lastPartAt)) >= Self.idleLimit
    }

    static func safeName(_ name: String) -> String {
        let last = (name.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? "")
            .precomposedStringWithCanonicalMapping
        var cleaned = String(RemoteFileDownload.visible(last).unicodeScalars.filter { $0 != "/" && $0 != "\\" && $0 != ":" })
            .trimmingCharacters(in: .whitespaces)
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        #if os(Windows)
        cleaned = cleaned.components(separatedBy: CharacterSet(charactersIn: "*?\"<>|")).joined(separator: "_")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        if PathRules.isReadAsAnotherNameOnWindows(cleaned) { cleaned = "file-" + cleaned }
        #endif
        guard !cleaned.isEmpty else { return "file" }
        guard cleaned.count > 120 || cleaned.utf8.count > 200 else { return cleaned }
        let ext = (cleaned as NSString).pathExtension
        let keep = ext.isEmpty || ext.count > 16 || ext.utf8.count > 100 ? "" : "." + ext
        var stem = String(cleaned.dropLast(keep.count).prefix(120 - keep.count))
        while stem.utf8.count + keep.utf8.count > 200 { stem.removeLast() }
        return stem.isEmpty ? "file" + keep : stem + keep
    }

    private func append(_ data: Data, to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
    }

    private func finish(_ upload: Upload) throws {
        #if os(Windows)
        DownloadMark.set(on: upload.partial)
        #endif
        try FileManager.default.moveItem(at: upload.partial, to: upload.file)
    }
}
