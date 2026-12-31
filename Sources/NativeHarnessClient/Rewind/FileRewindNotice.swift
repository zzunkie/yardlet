import Foundation

struct FileRewindNotice: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Equatable, Sendable {
        case reverted
        case reapplied
    }

    let kind: Kind
    let paths: [String]

    var timelineText: String {
        switch (kind, paths.count) {
        case (.reverted, 1): L10n.format("Reverted %d file", paths.count)
        case (.reverted, _): L10n.format("Reverted %d files", paths.count)
        case (.reapplied, 1): L10n.format("Reapplied %d file", paths.count)
        case (.reapplied, _): L10n.format("Reapplied %d files", paths.count)
        }
    }

    static func modelNote(for notices: [FileRewindNotice], listing limit: Int = 20) -> String? {
        var state: [String: Kind] = [:]
        var order: [String] = []
        for notice in notices {
            for path in notice.paths {
                if state[path] == nil { order.append(path) }
                state[path] = notice.kind
            }
        }
        guard !order.isEmpty else { return nil }
        var lines = ["Since your last turn, the person used Yardlet to put files in the workspace back without you."]
        for kind in [Kind.reverted, .reapplied] {
            let paths = order.filter { state[$0] == kind }
            guard !paths.isEmpty else { continue }
            let shown = paths.prefix(limit).joined(separator: ", ")
            let more = paths.count > limit ? " and \(paths.count - limit) more" : ""
            lines.append(kind == .reverted
                ? "Reverted to how they were before an earlier turn: \(shown)\(more)."
                : "Reapplied after an earlier revert: \(shown)\(more).")
        }
        lines.append("Read these files again before relying on what you remember of them.")
        return lines.joined(separator: "\n")
    }
}
