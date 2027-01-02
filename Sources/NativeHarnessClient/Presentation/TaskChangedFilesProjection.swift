import Foundation

struct TaskChangedFileRow: Identifiable, Equatable, Sendable {
    var id: String { relativePath }
    let relativePath: String
    let fileName: String
    let folder: String?
    let additions: Int
    let deletions: Int
    let isNew: Bool
}

enum TaskChangedFilesProjection {
    static func rows(
        entries: [TranscriptEntry],
        codexThread: CodexThreadState?,
        workspaceURL: URL
    ) -> [TaskChangedFileRow] {
        var order: [String] = []
        var byPath: [String: TaskChangedFileRow] = [:]

        func merge(path rawPath: String, additions: Int, deletions: Int, isNew: Bool) {
            let relative = relativePath(of: rawPath, workspaceURL: workspaceURL)
            guard !relative.isEmpty, !PathRules.current.isAbsolute(relative) else { return }
            if let existing = byPath[relative] {
                byPath[relative] = TaskChangedFileRow(
                    relativePath: relative,
                    fileName: existing.fileName,
                    folder: existing.folder,
                    additions: existing.additions + additions,
                    deletions: existing.deletions + deletions,
                    isNew: existing.isNew && isNew
                )
            } else {
                order.append(relative)
                let split = nameAndFolder(of: relative)
                byPath[relative] = TaskChangedFileRow(
                    relativePath: relative,
                    fileName: split.name,
                    folder: split.folder,
                    additions: additions,
                    deletions: deletions,
                    isNew: isNew
                )
            }
        }

        if let codexThread {
            for turn in codexThread.turns {
                for item in turn.items {
                    guard case let .fileChange(change) = item.content,
                          !["declined", "failed", "rejected"].contains(change.status.lowercased()) else { continue }
                    let projected = CodexFileChangeCardProjection.rows(
                        for: change,
                        isTurnFinished: turn.status.isTerminal,
                        workspaceURL: workspaceURL
                    )
                    for row in projected {
                        merge(
                            path: row.displayPath,
                            additions: row.lineCounts?.additions ?? 0,
                            deletions: row.lineCounts?.deletions ?? 0,
                            isNew: row.kind == .add
                        )
                    }
                }
            }
        }

        for entry in entries {
            guard case let .activity(activity, state) = entry.content, activity.outcome == nil else { continue }
            let phase: ConversationItemPhase = switch state {
            case .running: .running
            case .completed: .completed
            case .failed: .failed
            case .stopped: .stopped
            }
            for diff in activity.diffs {
                let row = ConversationFileChangeProjection.row(for: diff, phase: phase, workspaceURL: workspaceURL)
                merge(
                    path: row.displayPath,
                    additions: row.lineCounts?.additions ?? 0,
                    deletions: row.lineCounts?.deletions ?? 0,
                    isNew: row.kind == .add
                )
            }
        }

        return order.compactMap { byPath[$0] }
    }

    static func rows(from snapshot: DiffSnapshot) -> [TaskChangedFileRow] {
        snapshot.files.map { file in
            let split = nameAndFolder(of: file.path)
            let isNew = file.oldPath == nil && file.newPath != nil
            return TaskChangedFileRow(
                relativePath: file.path,
                fileName: split.name,
                folder: split.folder,
                additions: file.additionCount,
                deletions: file.deletionCount,
                isNew: isNew
            )
        }
    }

    static func nameAndFolder(of path: String) -> (name: String, folder: String?) {
        let name = URL(filePath: path).lastPathComponent
        guard let slash = path.lastIndex(of: "/"), slash != path.startIndex else {
            return (name, nil)
        }
        return (name, String(path[..<slash]))
    }

    private static func relativePath(of path: String, workspaceURL: URL) -> String {
        guard PathRules.current.isAbsolute(path) else { return path }
        let root = WorkspaceFileLocation.normalizedPath(of: workspaceURL)
        let target = WorkspaceFileLocation.normalizedPath(of: URL(filePath: path))
        return PathRules.current.relativePath(of: target, in: root) ?? path
    }
}
