import Foundation
import Observation
import YardletRemote

@MainActor @Observable
final class TranscriptWebImages {
    enum Phase: Equatable {
        case loading
        case loaded(URL)
        case failed
    }

    private(set) var phases: [URL: Phase] = [:]
    @ObservationIgnored private let owner = TranscriptMemoryImages.Owner()
    @ObservationIgnored private var loads: [URL: Task<Void, Never>] = [:]
    @ObservationIgnored private let fetch: @Sendable (URL) async -> Data?

    init(fetch: @escaping @Sendable (URL) async -> Data?) {
        self.fetch = fetch
    }

    func phase(_ url: URL) -> Phase? { phases[url] }

    func loaded(_ url: URL) -> URL? {
        if case let .loaded(memory)? = phases[url] { return memory }
        return nil
    }

    func load(_ url: URL) {
        guard phases[url] == nil || phases[url] == .failed else { return }
        phases[url] = .loading
        let fetch = fetch, owner = owner
        loads[url] = Task { [weak self] in
            let data = await fetch(url)
            guard let self, !Task.isCancelled else { return }
            self.loads[url] = nil
            self.phases[url] = data.map { .loaded(TranscriptMemoryImages.shared.keep($0, for: owner)) } ?? .failed
        }
    }

    isolated deinit {
        loads.values.forEach { $0.cancel() }
    }
}

final class TranscriptMemoryImages: @unchecked Sendable {
    static let shared = TranscriptMemoryImages()
    static let scheme = "yardlet-memory-image"

    final class Owner: Sendable {
        let id = UUID()
        deinit { TranscriptMemoryImages.shared.forget(owner: id) }
    }

    private let lock = NSLock()
    private var entries: [String: (owner: UUID, data: Data)] = [:]
    private var forgotten: (@Sendable (URL) -> Void)?

    func whenForgotten(_ action: @escaping @Sendable (URL) -> Void) {
        lock.withLock { forgotten = action }
    }

    func keep(_ data: Data, for owner: Owner) -> URL {
        let url = URL(string: "\(Self.scheme):\(UUID().uuidString.lowercased())")!
        lock.withLock { entries[url.absoluteString] = (owner.id, data) }
        return url
    }

    func data(for url: URL) -> Data? {
        lock.withLock { entries[url.absoluteString]?.data }
    }

    private func forget(owner: UUID) {
        let (gone, forgotten) = lock.withLock {
            let keys = entries.filter { $0.value.owner == owner }.map(\.key)
            keys.forEach { entries.removeValue(forKey: $0) }
            return (keys, self.forgotten)
        }
        for key in gone {
            if let url = URL(string: key) { forgotten?(url) }
        }
    }
}

enum TranscriptWebImageLoader {
    static let maximumBytes = 20 * 1_048_576
    static let accepted = "image/avif,image/webp,image/png,image/jpeg,image/gif,image/*;q=0.8"

    static func host(_ url: URL) -> String? {
        guard url.scheme?.lowercased() == "https", let host = url.host(percentEncoded: false), !host.isEmpty else { return nil }
        return host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
    }

    static func isImage(type: String?) -> Bool {
        guard let type = type?.lowercased() else { return false }
        return type.hasPrefix("image/") && !type.hasPrefix("image/svg")
    }

    static func isPublic(address text: String) -> Bool {
        guard let bytes = RemoteAddressSelection.numbers(of: text) else { return false }
        return bytes.count == 4 ? isPublic(v4: bytes) : isPublic(v6: bytes)
    }

    private static func isPublic(v6 bytes: [UInt8]) -> Bool {
        let embeddedV4 = Array(bytes[12...])
        if bytes[0..<10].allSatisfy({ $0 == 0 }), bytes[10] == 0xff, bytes[11] == 0xff { return isPublic(v4: embeddedV4) }
        if bytes[0..<12].allSatisfy({ $0 == 0 }) { return false }
        if bytes[0..<12] == [0x00, 0x64, 0xff, 0x9b, 0, 0, 0, 0, 0, 0, 0, 0] { return isPublic(v4: embeddedV4) }
        if bytes[0] == 0xff { return false }
        if bytes[0] == 0x20, bytes[1] == 0x01, bytes[2] == 0x0d, bytes[3] == 0xb8 { return false }
        if bytes[0] == 0x20, bytes[1] == 0x01, bytes[2] == 0, bytes[3] == 0 { return false }
        if bytes[0] == 0x20, bytes[1] == 0x02 { return isPublic(v4: Array(bytes[2..<6])) }
        if bytes[0] & 0xfe == 0xfc { return false }
        if bytes[0] == 0xfe, bytes[1] & 0xc0 == 0x80 || bytes[1] & 0xc0 == 0xc0 { return false }
        return true
    }

    private static func isPublic(v4 bytes: [UInt8]) -> Bool {
        let (a, b, c) = (bytes[0], bytes[1], bytes[2])
        switch a {
        case 0, 10, 127: return false
        case 100 where b & 0xc0 == 64: return false
        case 169 where b == 254: return false
        case 172 where b & 0xf0 == 16: return false
        case 192 where b == 168 || (b == 0 && c == 0) || (b == 0 && c == 2): return false
        case 198 where b & 0xfe == 18 || (b == 51 && c == 100): return false
        case 203 where b == 0 && c == 113: return false
        case 224...: return false
        default: return true
        }
    }
}
