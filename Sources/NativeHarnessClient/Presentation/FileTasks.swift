import Foundation

struct FileTasks: Equatable, Sendable {
    struct Item: Identifiable, Equatable, Sendable {
        let id: UUID
        let title: String
        let harness: HarnessKind
        let at: Date
        let callID: String

        var help: String { "\(title) · \(harness.displayName) · \(at.formatted(date: .abbreviated, time: .shortened))" }

        func name(in taskID: UUID?) -> String { id == taskID ? L10n.string("This task") : title }
    }

    static let lineLimit = 2
    static let menuLimit = 10

    var edited: [Item] = []
    var readOnly: [Item] = []

    var isEmpty: Bool { edited.isEmpty && readOnly.isEmpty }
    var more: [Item] { Array(edited.dropFirst(Self.lineLimit)) }

    var moreTitle: String? {
        guard !more.isEmpty || !readOnly.isEmpty else { return nil }
        return edited.isEmpty ? L10n.counted(readOnly.count, "Read in %lld task", "Read in %lld tasks")
            : L10n.format("%d more", more.count + readOnly.count)
    }
}

struct FileTaskServices {
    let currentTaskID: UUID?
    let lookup: @MainActor (URL) async -> FileTasks
    let open: @MainActor (FileTasks.Item) -> Void
}
