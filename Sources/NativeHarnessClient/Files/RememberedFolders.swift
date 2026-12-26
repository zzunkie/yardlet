import Foundation
import Observation

@MainActor
@Observable
final class RememberedFolders {
    struct Facts: Equatable, Sendable {
        var isFolder = true
        var isInRepository = false
    }

    typealias Look = @MainActor (URL) async -> Facts

    static let shared = RememberedFolders()

    private(set) var known: [URL: Facts] = [:]
    @ObservationIgnored private var asked: [URL: ContinuousClock.Instant] = [:]
    @ObservationIgnored private var looks: [URL: Task<Void, Never>] = [:]
    @ObservationIgnored private let stays: Duration
    @ObservationIgnored private let isQuick: (URL) -> Bool
    @ObservationIgnored private let look: Look

    init(stays: Duration = .seconds(5), isQuick: @escaping (URL) -> Bool = { DiskLook.isQuick($0) },
         look: @escaping Look = RememberedFolders.look) {
        self.stays = stays
        self.isQuick = isQuick
        self.look = look
    }

    func isFolder(_ folder: URL) -> Bool {
        isQuick(folder) ? DiskLook.holdsFolder(folder) : remembered(folder).isFolder
    }

    func isInRepository(_ folder: URL) -> Bool {
        isQuick(folder) ? GitWorktreeOriginResolver.isInRepository(folder) : remembered(folder).isInRepository
    }

    func refresh(_ folder: URL) async {
        guard !isQuick(folder), isDue(folder) || looks[folder] != nil else { return }
        await read(folder).value
    }

    private func remembered(_ folder: URL) -> Facts {
        if isDue(folder) { read(folder) }
        return known[folder] ?? Facts()
    }

    private func isDue(_ folder: URL) -> Bool {
        asked[folder].map { $0.duration(to: .now) >= stays } ?? true
    }

    @discardableResult
    private func read(_ folder: URL) -> Task<Void, Never> {
        if let running = looks[folder] { return running }
        let task = Task {
            let facts = await look(folder)
            looks[folder] = nil
            asked[folder] = .now
            if known[folder] != facts { known[folder] = facts }
        }
        looks[folder] = task
        return task
    }

    static func look(at folder: URL) async -> Facts {
        await DiskLook.wait(at: folder) {
            let exists = DiskLook.holdsFolder(folder)
            return Facts(isFolder: exists, isInRepository: exists && GitWorktreeOriginResolver.isInRepository(folder))
        }
    }
}
