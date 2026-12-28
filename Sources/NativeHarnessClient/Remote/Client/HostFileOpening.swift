import Foundation
import Observation

@MainActor
@Observable
final class HostFileOpening {
    enum Place: CaseIterable {
        case itsApp, folder
    }

    struct File: Hashable {
        let taskID: String
        let path: String
    }

    struct Doors {
        var runs: (URL) -> Bool
        var open: @MainActor (_ copy: URL, _ refused: @escaping @MainActor @Sendable () -> Void) -> Void
        var reveal: @MainActor (URL) -> Void
    }

    private(set) var fetching: Set<File> = []
    @ObservationIgnored private let copy: @MainActor (File) async -> Result<URL, RemoteHostFiles.Failure>

    init(copy: @escaping @MainActor (File) async -> Result<URL, RemoteHostFiles.Failure>) {
        self.copy = copy
    }

    func open(_ file: File, in place: Place, doors: Doors, host: String, tell: @escaping @MainActor @Sendable (String?) -> Void) {
        guard fetching.insert(file).inserted else { return }
        tell(nil)
        Task {
            let result = await copy(file)
            fetching.remove(file)
            switch result {
            case let .success(copy) where place == .folder || doors.runs(copy):
                doors.reveal(copy)
            case let .success(copy):
                doors.open(copy) { tell(L10n.format("%@ could not be opened in its app.", copy.lastPathComponent)) }
            case let .failure(failure):
                tell(failure.message(host: host))
            }
        }
    }

    nonisolated static func places(of path: String, runs: (URL) -> Bool) -> [Place] {
        guard let last = path.last, last != "/", last != "\\" else { return [] }
        return runs(expectedCopy(of: path)) ? [.folder] : Place.allCases
    }

    nonisolated static func expectedCopy(of path: String) -> URL {
        FileManager.default.temporaryDirectory.appending(path: RemoteHostFiles.folderName, directoryHint: .isDirectory)
            .appending(path: RemoteHostFiles.copyName(for: path), directoryHint: .notDirectory)
    }
}

extension RemoteHostModel {
    func openCopy(of path: String, taskID: String, in place: HostFileOpening.Place, doors: HostFileOpening.Doors) {
        files.opening.open(.init(taskID: taskID, path: path), in: place, doors: doors, host: name) { [weak self] in
            self?.commandError = $0
        }
    }
}
