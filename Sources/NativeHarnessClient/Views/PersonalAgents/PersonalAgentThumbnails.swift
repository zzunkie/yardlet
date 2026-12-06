import Foundation

@MainActor
final class PersonalAgentThumbnails: PersonalAgentThumbnailStore {
    static let concurrentReads = 2
    static let costLimit = 64 * 1_048_576

    private let previews: TranscriptImageThumbnails
    private var failed: Set<String> = []
    private var reading = 0
    private var waiting: [(id: UUID, resume: CheckedContinuation<Bool, Never>)] = []
    private(set) var reads = 0
    private(set) var mostAtOnce = 0

    init(keepsEntriesForTesting: Bool = false) {
        previews = TranscriptImageThumbnails(costLimit: Self.costLimit, keepsEntriesForTesting: keepsEntriesForTesting)
    }

    static func key(room: String, file: String) -> String { room + "/" + file }

    private static func entry(_ key: String, _ size: TranscriptImageThumbnails.Size) -> String {
        key + "#" + size.rawValue
    }

    func cached(_ key: String, size: TranscriptImageThumbnails.Size) -> TranscriptImageThumbnails.Preview? {
        if failed.contains(Self.entry(key, size)) { return .unavailable }
        if case let .image(image)? = previews.cachedPreview(forKey: key, size: size) { return .image(image) }
        return nil
    }

    func fail(_ key: String, size: TranscriptImageThumbnails.Size) { failed.insert(Self.entry(key, size)) }
    func retry(_ key: String, size: TranscriptImageThumbnails.Size) { failed.remove(Self.entry(key, size)) }
    func forgetFailures() { failed = [] }

    func decode(_ data: Data, key: String, size: TranscriptImageThumbnails.Size) async -> TranscriptImageThumbnails.Preview {
        await previews.preview(of: data, forKey: key, size: size)
    }

    func slot() async -> Bool {
        if reading < Self.concurrentReads {
            take()
            return true
        }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled { continuation.resume(returning: false) }
                else { waiting.append((id, continuation)) }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.stopWaiting(id) }
        }
    }

    func release() {
        if waiting.isEmpty { reading -= 1 }
        else { waiting.removeFirst().resume.resume(returning: true) }
    }

    func noteRead() { reads += 1 }

    private func take() {
        reading += 1
        mostAtOnce = max(mostAtOnce, reading)
    }

    private func stopWaiting(_ id: UUID) {
        guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: index).resume.resume(returning: false)
    }
}
