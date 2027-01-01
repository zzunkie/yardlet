import Foundation

@MainActor
final class FileRewindReviewing {
    enum Request: Equatable {
        case rewind
        case reapply(Foundation.UUID)
    }

    enum Work: Equatable {
        case none, reading, writing
    }

    static let rowsAtOnce = 200

    let request: Request
    private let actions: TaskFileRewindActions
    private let isIdle: @MainActor () -> Bool
    private(set) var work = Work.none
    private(set) var review: FileRewindReview?
    private(set) var selection: Set<String> = []
    private(set) var conflict: [String] = []
    private(set) var problem: String?
    private(set) var isStale = false

    init(_ request: Request, actions: TaskFileRewindActions, isIdle: @escaping @MainActor () -> Bool) {
        self.request = request
        self.actions = actions
        self.isIdle = isIdle
    }

    var isReapply: Bool { request != .rewind }

    var title: String {
        L10n.string(isReapply ? "Reapply the files you rewound?" : "Rewind the files this turn changed?")
    }

    var message: String {
        L10n.string(isReapply ? "The files go back to how they were before the rewind. The conversation stays as it is."
                              : "Only the files go back to how they were before. The conversation stays as it is.")
    }

    var confirmation: String { L10n.string(isReapply ? "Reapply" : "Rewind") }

    var canApply: Bool {
        let isReady = isIdle()
        return isReady && work == .none && review != nil && !selection.isEmpty && !isStale
    }

    var spoken: String {
        let changed = conflict.isEmpty ? [] : [Self.conflictTitle] + conflict
        let nothing = review?.files.isEmpty == true ? [L10n.string("No files to change.")] : []
        return (changed + [problem].compactMap(\.self) + nothing).joined(separator: "\n")
    }

    static var conflictTitle: String {
        L10n.string("These files changed after this list was made, so nothing was changed:")
    }

    func choose(_ path: String, _ isChosen: Bool) {
        guard work == .none, review?.supportsFileSelection == true else { return }
        if isChosen { selection.insert(path) } else { selection.remove(path) }
    }

    func load() async {
        guard work == .none else { return }
        work = .reading
        problem = nil
        defer { work = .none }
        do {
            let next = switch request {
            case .rewind: try await actions.review()
            case let .reapply(recordID): try await actions.reviewReapply(recordID)
            }
            review = next
            selection = next.defaultSelection
            isStale = false
        } catch {
            review = nil
            selection = []
            problem = error.localizedDescription
            isStale = true
        }
        conflict = []
    }

    func apply(whileWriting changed: @MainActor () -> Void = {}) async -> Bool {
        guard canApply, let review else { return false }
        work = .writing
        problem = nil
        changed()
        defer { work = .none }
        do {
            _ = try await actions.apply(review, selection)
            return true
        } catch let FileRewindError.changedSincePreview(paths) where !paths.isEmpty {
            conflict = paths
        } catch {
            problem = error.localizedDescription
        }
        isStale = true
        return false
    }
}
