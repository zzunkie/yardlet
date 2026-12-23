import Foundation

@MainActor
enum TerminalCloseQuestion {
    static func title(closing count: Int) -> String {
        count > 1 ? L10n.format("Close %d terminals?", count) : L10n.string("Close terminal?")
    }

    static func message(closing shells: [NativeTerminalSession], titles: [ObjectIdentifier: String]) -> String {
        if shells.contains(where: \.foregroundIsUnknown) {
            return L10n.string(shells.count == 1
                ? "Closing this terminal stops any commands that are running."
                : "Closing these terminals stops any commands that are running.")
        }
        let running = shells.filter(\.isRunningProgram)
        guard running.count == 1, let shell = running.first else {
            return L10n.format("Commands are still running in %d terminals. Closing them stops them.", running.count)
        }
        let name = titles[ObjectIdentifier(shell)] ?? TerminalTabTitle.defaultTitle(of: shell)
        return L10n.format(shells.count > 1 ? "A command is still running in %@. Closing the terminals stops it."
                                            : "A command is still running in %@. Closing the terminal stops it.", name)
    }
}

@MainActor
enum TerminalSelectionText {
    static func attach(_ selection: String, from title: String, to draft: some ComposerDraftEditing) {
        let text = appending(selection, from: title, to: draft.text)
        draft.text = text
        draft.rememberSelection(NSRange(location: text.utf16.count, length: 0), in: text)
    }

    static func appending(_ selection: String, from title: String, to text: String) -> String {
        let body = selection.trimmingCharacters(in: .newlines)
        var fence = "```"
        while body.contains(fence) { fence += "`" }
        let block = L10n.format("Terminal (%@):", title) + "\n" + fence + "\n" + body + "\n" + fence + "\n"
        let kept = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : text
        guard !kept.isEmpty else { return block }
        return kept + (kept.hasSuffix("\n\n") ? "" : kept.hasSuffix("\n") ? "\n" : "\n\n") + block
    }
}
