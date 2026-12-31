import Foundation

struct CodexSkippedHooks: Equatable, Sendable {
    let count: Int
    let mark: String

    init?(_ response: JSONValue?) {
        let hooks = (response?["data"]?.arrayValue ?? []).flatMap { $0["hooks"]?.arrayValue ?? [] }
        let skipped = Set(hooks.compactMap { hook -> String? in
            guard hook["enabled"]?.boolValue == true,
                  ["untrusted", "modified"].contains(hook["trustStatus"]?.stringValue),
                  let key = hook["key"]?.stringValue else { return nil }
            return "\(key)\n\(hook["currentHash"]?.stringValue ?? "")"
        })
        guard !skipped.isEmpty else { return nil }
        count = skipped.count
        mark = WorkspaceFileReplacement.digest(Data(skipped.sorted().joined(separator: "\n\n").utf8))
    }

    var notice: JSONValue {
        .object([
            "summary": .string(count == 1 ? L10n.string("Codex skips a hook that hasn't been reviewed.")
                : L10n.format("Codex skips %lld hooks that haven't been reviewed.", Int64(count))),
            "details": .string(L10n.string("Hooks are commands Codex runs by itself while it works. To review them, run “codex” in a terminal in this folder and type /hooks."))
        ])
    }
}
