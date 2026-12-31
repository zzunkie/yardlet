import Foundation

struct FileRewindReview: Identifiable, Sendable {
    enum Source: Sendable {
        case snapshot(TurnRewindPreview)
        case harness(FileRewindPreview, turnIDs: [UUID], root: String, paths: [String])
    }

    struct File: Equatable, Identifiable, Sendable {
        let path: String
        let action: RewindFileAction
        let isSelectedByDefault: Bool
        let unselectedReason: RewindUnselectedReason?

        var id: String { path }
    }

    let id = UUID()
    let taskID: UUID
    let isReapply: Bool
    let files: [File]
    let skipped: [RewindSkippedFile]
    let source: Source

    var supportsFileSelection: Bool {
        if case .snapshot = source { return true }
        return false
    }

    var defaultSelection: Set<String> {
        supportsFileSelection ? Set(files.filter(\.isSelectedByDefault).map(\.path)) : Set(files.map(\.path))
    }

    init(_ preview: TurnRewindPreview) {
        taskID = preview.taskID
        if case .reapply = preview.kind { isReapply = true } else { isReapply = false }
        files = preview.files.map {
            File(path: $0.path, action: $0.action, isSelectedByDefault: $0.isSelectedByDefault,
                 unselectedReason: $0.unselectedReason)
        }
        skipped = preview.skipped
        source = .snapshot(preview)
    }

    init(harness preview: FileRewindPreview, taskID: UUID, turn: TurnSnapshotRecord, workspace: URL) {
        self.taskID = taskID
        isReapply = false
        let root = URL(filePath: turn.workspaceRoot, directoryHint: .isDirectory)
        let reported = preview.result.filesChanged ?? []
        var seen = Set<String>()
        let paths = reported.compactMap { FileRewindCenter.relativePath(of: $0, workspace: workspace, root: root) }
            .filter { seen.insert($0).inserted }
        let changes = Dictionary(turn.changes.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        files = paths.map { path in
            let action: RewindFileAction = switch (changes[path]?.before, changes[path]?.after) {
            case (.absent?, _): .remove
            case (_, .absent?): .recreate
            default: .restore
            }
            return File(path: path, action: action, isSelectedByDefault: true, unselectedReason: nil)
        }
        skipped = FileRewindCenter.harnessUnsupportedFiles(harnessFiles: reported, workspace: workspace, turns: [turn])
        source = .harness(preview, turnIDs: [turn.id], root: turn.workspaceRoot, paths: paths)
    }
}
