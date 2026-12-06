import AppKit
import SwiftUI

@MainActor
final class ConnectorIconStore {
    typealias Environment = ConnectorIconStoreEnvironment

    nonisolated static let shared = ConnectorIconStore(environment: .live)

    static let retryAfter: TimeInterval = 24 * 60 * 60
    static let maximumBytes = 1_000_000

    private let environment: Environment
    private var images: [URL: NSImage]
    private var missed: Set<URL>
    private var loads: [URL: Task<NSImage?, Never>]

    nonisolated init(environment: Environment) {
        self.environment = environment
        images = [:]
        missed = []
        loads = [:]
    }

    func cachedImage(for urls: [URL]) -> NSImage? {
        urls.lazy.compactMap { self.images[$0] }.first
    }

    func image(for urls: [URL]) async -> NSImage? {
        if let cached = cachedImage(for: urls) { return cached }
        for url in urls {
            if let image = await load(url) { return image }
        }
        return nil
    }

    func insert(_ image: NSImage, for url: URL) {
        images[url] = image
    }

    private func load(_ url: URL) async -> NSImage? {
        if let image = images[url] { return image }
        guard !missed.contains(url) else { return nil }
        if let running = loads[url] { return await running.value }
        let task = Task { await self.fetch(url) }
        loads[url] = task
        let image = await task.value
        loads[url] = nil
        if let image { images[url] = image } else { missed.insert(url) }
        return image
    }

    private func fetch(_ url: URL) async -> NSImage? {
        if url.scheme?.lowercased() == "data" { return Self.decodeDataURL(url).flatMap(Self.picture) }
        if url.isFileURL {
            let path = url.path(percentEncoded: false)
            return path.hasSuffix(".app") && FileManager.default.fileExists(atPath: path) ? NSWorkspace.shared.icon(forFile: path) : nil
        }
        let file = environment.directory?.appending(path: Self.fileName(for: url))
        let miss = file?.appendingPathExtension("miss")
        if let file, let data = try? Data(contentsOf: file), let image = Self.picture(data) { return image }
        if let miss, let date = (try? miss.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
           environment.now().timeIntervalSince(date) < Self.retryAfter {
            return nil
        }
        let data = try? await environment.fetch(url)
        guard let data, data.count <= Self.maximumBytes, let image = Self.picture(data) else {
            if let miss, let directory = environment.directory {
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try? Data().write(to: miss)
                try? FileManager.default.setAttributes([.modificationDate: environment.now()], ofItemAtPath: miss.path)
            }
            return nil
        }
        if let file, let directory = environment.directory {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
            if let miss { try? FileManager.default.removeItem(at: miss) }
        }
        return image
    }

    private static func picture(_ data: Data) -> NSImage? {
        guard let image = NSImage(data: data), image.size.width > 0, image.size.height > 0 else { return nil }
        return image
    }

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
        return String(format: "%016llx", hash)
    }

    @Sendable
    nonisolated static func download(_ url: URL) async throws -> Data {
        guard url.scheme?.lowercased() == "https" else { throw URLError(.unsupportedURL) }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("image/avif,image/webp,image/png,image/svg+xml,image/*;q=0.8,*/*;q=0.5", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              http.url?.scheme?.lowercased() == "https" else { throw URLError(.badServerResponse) }
        return data
    }

    private nonisolated static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForResource = 30
        return URLSession(configuration: configuration)
    }()
}

nonisolated struct ConnectorIconStoreEnvironment: Sendable {
    var fetch: @Sendable (URL) async throws -> Data
    var directory: URL?
    var now: @Sendable () -> Date

    static var live: ConnectorIconStoreEnvironment {
        guard NSClassFromString("XCTestCase") == nil else {
            return ConnectorIconStoreEnvironment(fetch: { _ in throw URLError(.notConnectedToInternet) }, directory: nil, now: { Date() })
        }
        let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appending(path: Bundle.main.bundleIdentifier ?? "com.zzunkie.yardlet", directoryHint: .isDirectory)
            .appending(path: "ConnectorIcons", directoryHint: .isDirectory)
        return ConnectorIconStoreEnvironment(fetch: { try await ConnectorIconStore.download($0) }, directory: directory, now: { Date() })
    }
}

private struct ConnectorIconStoreKey: EnvironmentKey {
    nonisolated static let defaultValue: ConnectorIconStore = .shared
}

extension EnvironmentValues {
    var connectorIconStore: ConnectorIconStore {
        get { self[ConnectorIconStoreKey.self] }
        set { self[ConnectorIconStoreKey.self] = newValue }
    }
}
