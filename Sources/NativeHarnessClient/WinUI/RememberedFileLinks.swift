import Foundation

@MainActor
final class RememberedFileLinks {
    typealias Look = @MainActor ([String], URL) async -> [String: URL]?

    static let shared = RememberedFileLinks()
    private static let mostKept = 4_000

    private struct Answer {
        let file: URL?
        let asOf: ContinuousClock.Instant
    }

    private struct Folder {
        var answers: [String: Answer] = [:]
        var wanted: Set<String> = []
        var asked: Set<String> = []
        var look: Task<Void, Never>?
        var restsUntil: ContinuousClock.Instant?
    }

    private let stays: Duration
    private let rest: Duration
    private let look: Look
    private var folders: [URL: Folder] = [:]

    init(stays: Duration = .seconds(5), rest: Duration = .seconds(30), look: @escaping Look = RememberedFileLinks.find) {
        self.stays = stays
        self.rest = rest
        self.look = look
    }

    func known(_ names: [String], in folder: URL) -> [String: URL] {
        guard let answers = folders[folder]?.answers else { return [:] }
        return names.reduce(into: [:]) { $0[$1] = answers[$1]?.file }
    }

    func ask(_ names: [String], in folder: URL) async -> Bool {
        let before = known(names, in: folder)
        var place = folders[folder] ?? Folder()
        let now = ContinuousClock.now
        if let end = place.restsUntil, now < end { return false }
        place.wanted.formUnion(names.filter { name in
            !place.asked.contains(name) && place.answers[name].map { $0.asOf.duration(to: now) >= stays } != false
        })
        guard !place.wanted.isEmpty || place.asked.contains(where: names.contains) else { return false }
        let look = place.look ?? Task { await self.readWanted(in: folder) }
        place.look = look
        folders[folder] = place
        await look.value
        return known(names, in: folder) != before
    }

    private func readWanted(in folder: URL) async {
        while let names = folders[folder]?.wanted, !names.isEmpty {
            folders[folder]?.wanted = []
            folders[folder]?.asked = names
            let found = await look(names.sorted(), folder)
            let now = ContinuousClock.now
            folders[folder]?.asked = []
            guard let found else {
                folders[folder]?.wanted = []
                folders[folder]?.restsUntil = now + rest
                break
            }
            if folders[folder].map({ $0.answers.count + names.count > Self.mostKept }) == true { folders[folder]?.answers = [:] }
            for name in names { folders[folder]?.answers[name] = Answer(file: found[name], asOf: now) }
        }
        folders[folder]?.look = nil
    }

    static func find(_ names: [String], in folder: URL) async -> [String: URL]? {
        await DiskLook.wait(at: folder) {
            guard FileManager.default.fileExists(atPath: folder.nativePath) else { return nil }
            return names.reduce(into: [:]) { $0[$1] = TranscriptFileReference.url(for: $1, in: folder, waiting: true) }
        }
    }
}
