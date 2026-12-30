import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import YardletRemote

struct ConnectorIconFiles: Sendable {
    var fetch: @Sendable (URL) async throws -> Data
    var directory: URL?
    var now: @Sendable () -> Date

    static let retryAfter: TimeInterval = 24 * 60 * 60
    static let maximumBytes = 1_000_000

    static func live(in directory: URL?,
                     fetch: @escaping @Sendable (URL) async throws -> Data = { try await ConnectorIconFiles.download($0) }) -> ConnectorIconFiles {
        guard NSClassFromString("XCTestCase") == nil else {
            return ConnectorIconFiles(fetch: { _ in throw URLError(.notConnectedToInternet) }, directory: nil, now: { Date() })
        }
        return ConnectorIconFiles(fetch: fetch, directory: directory, now: { Date() })
    }

    func saved(_ url: URL) -> Data? {
        file(url).flatMap { try? Data(contentsOf: $0) }
    }

    func isMissed(_ url: URL) -> Bool {
        guard let miss = miss(url),
              let date = (try? miss.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else { return false }
        return now().timeIntervalSince(date) < Self.retryAfter
    }

    func downloaded(_ url: URL) async -> Data? {
        guard let data = try? await fetch(url), data.count <= Self.maximumBytes else { return nil }
        return data
    }

    func keep(_ data: Data?, for url: URL) {
        guard let directory, let file = file(url), let miss = miss(url) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data {
            try? KeptFile.replace(file, with: data)
            try? FileManager.default.removeItem(at: miss)
        } else {
            try? Data().write(to: miss)
            try? FileManager.default.setAttributes([.modificationDate: now()], ofItemAtPath: miss.path)
        }
    }

    private func file(_ url: URL) -> URL? { directory?.appending(path: Self.fileName(for: url)) }

    private func miss(_ url: URL) -> URL? { file(url)?.appendingPathExtension("miss") }

    static func decodeDataURL(_ url: URL) -> Data? {
        let text = url.absoluteString
        guard let comma = text.firstIndex(of: ","), text.lowercased().hasPrefix("data:image/") else { return nil }
        let header = text[..<comma].lowercased()
        let payload = String(text[text.index(after: comma)...])
        if header.hasSuffix(";base64") { return Data(base64Encoded: payload.removingPercentEncoding ?? payload) }
        return payload.removingPercentEncoding.map { Data($0.utf8) }
    }

    static func fileName(for url: URL) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in url.absoluteString.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        let digits = String(hash, radix: 16)
        return String(repeating: "0", count: 16 - digits.count) + digits
    }

    @Sendable
    static func download(_ url: URL) async throws -> Data {
        try await download(url) { try await session.data(for: $0) }
    }

    static func download(_ url: URL, ask: @Sendable (URLRequest) async throws -> (Data, URLResponse)) async throws -> Data {
        guard url.scheme?.lowercased() == "https" else { throw URLError(.unsupportedURL) }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("image/avif,image/webp,image/png,image/svg+xml,image/*;q=0.8,*/*;q=0.5", forHTTPHeaderField: "Accept")
        let (data, response) = try await ask(request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              http.url?.scheme?.lowercased() == "https" else { throw URLError(.badServerResponse) }
        return data
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForResource = 30
        return URLSession(configuration: configuration)
    }()
}

@MainActor
final class ConnectorIconLoader<Picture> {
    private let files: ConnectorIconFiles
    private let read: @MainActor (Data) async -> Picture?
    private let local: @MainActor (URL) -> Picture?
    private var pictures: [URL: Picture] = [:]
    private var missed: Set<URL> = []
    private var loads: [URL: Task<Void, Never>] = [:]

    nonisolated init(files: ConnectorIconFiles, local: @escaping @MainActor (URL) -> Picture? = { _ in nil },
                     read: @escaping @MainActor (Data) async -> Picture?) {
        self.files = files
        self.local = local
        self.read = read
    }

    func cached(_ urls: [URL]) -> Picture? {
        urls.lazy.compactMap { self.pictures[$0] }.first
    }

    func insert(_ picture: Picture, for url: URL) {
        pictures[url] = picture
    }

    func picture(_ urls: [URL]) async -> Picture? {
        if let cached = cached(urls) { return cached }
        for url in urls {
            if let picture = await load(url) { return picture }
        }
        return nil
    }

    private func load(_ url: URL) async -> Picture? {
        if let picture = pictures[url] { return picture }
        guard !missed.contains(url) else { return nil }
        if let running = loads[url] {
            await running.value
        } else {
            let task = Task {
                if let picture = await find(url) { pictures[url] = picture } else { missed.insert(url) }
            }
            loads[url] = task
            await task.value
            loads[url] = nil
        }
        return pictures[url]
    }

    private func find(_ url: URL) async -> Picture? {
        if url.scheme?.lowercased() == "data" {
            guard let data = ConnectorIconFiles.decodeDataURL(url) else { return nil }
            return await read(data)
        }
        if url.isFileURL { return local(url) }
        let files = files
        if let data = await Task.detached(operation: { files.saved(url) }).value, let picture = await read(data) { return picture }
        guard await !Task.detached(operation: { files.isMissed(url) }).value else { return nil }
        let data = await files.downloaded(url)
        var picture: Picture?
        if let data { picture = await read(data) }
        let kept = picture == nil ? nil : data
        await Task.detached { files.keep(kept, for: url) }.value
        return picture
    }
}
