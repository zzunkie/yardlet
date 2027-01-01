import Foundation
import YardletRemote

enum TurnScopedChangedFiles {
    static func paths(from turns: [TurnSnapshotRecord], in ranges: [TaskHandoffRange]) -> [String] {
        let inside = turns
            .filter { turn in ranges.contains { $0.contains(turn.startedAt) } }
            .sorted { $0.startedAt < $1.startedAt }
        var first: [String: RewindFileState] = [:]
        var last: [String: RewindFileState] = [:]
        var order: [String] = []
        for turn in inside {
            for change in turn.changes {
                let path = absolute(change.path, root: turn.workspaceRoot)
                if first[path] == nil {
                    first[path] = change.before
                    order.append(path)
                }
                last[path] = change.after
            }
        }
        return order.filter { first[$0] != last[$0] }
    }

    static func absolute(_ path: String, root: String) -> String {
        guard !PathRules.current.isAbsolute(path), !root.isEmpty else { return path }
        return ContextBundleBuilder.lexicallyNormalizedPath(
            URL(filePath: root, directoryHint: .isDirectory).appending(path: path).path(percentEncoded: false))
    }
}
