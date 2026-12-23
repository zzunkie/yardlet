import AppKit
import SwiftUI

@MainActor
final class ConnectorIconStore {
    nonisolated static let shared = ConnectorIconStore(files: .live(
        in: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appending(path: Bundle.main.bundleIdentifier ?? "com.zzunkie.yardlet", directoryHint: .isDirectory)
            .appending(path: "ConnectorIcons", directoryHint: .isDirectory)))

    private let loader: ConnectorIconLoader<NSImage>

    nonisolated init(files: ConnectorIconFiles) {
        loader = ConnectorIconLoader(files: files, local: { Self.appIcon($0) }, read: { Self.picture($0) })
    }

    func cachedImage(for urls: [URL]) -> NSImage? { loader.cached(urls) }

    func image(for urls: [URL]) async -> NSImage? { await loader.picture(urls) }

    func insert(_ image: NSImage, for url: URL) { loader.insert(image, for: url) }

    private static func appIcon(_ url: URL) -> NSImage? {
        let path = url.path(percentEncoded: false)
        return path.hasSuffix(".app") && FileManager.default.fileExists(atPath: path) ? NSWorkspace.shared.icon(forFile: path) : nil
    }

    private static func picture(_ data: Data) -> NSImage? {
        guard let image = NSImage(data: data), image.size.width > 0, image.size.height > 0 else { return nil }
        return image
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
