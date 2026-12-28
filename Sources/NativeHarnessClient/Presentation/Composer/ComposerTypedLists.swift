import Foundation

enum ComposerTypedLists {
    static func commandQuery(
        in text: String, offersCommands: Bool, isFocused: Bool, isCommandMenuOpen: Bool, isBashMode: Bool,
        dismissedText: String?
    ) -> String? {
        guard offersCommands, isFocused, !isCommandMenuOpen, !isBashMode, dismissedText != text else { return nil }
        return ComposerCommands.query(in: text)
    }

    static func mention(
        in text: String, caret: ComposerCaret?, offersMentions: Bool, hasRoots: Bool, isFocused: Bool,
        isMenuOpen: Bool, isBashMode: Bool, showsCommands: Bool, dismissedText: String?
    ) -> ComposerMentionToken? {
        guard offersMentions, hasRoots, isFocused, !isBashMode, !isMenuOpen, !showsCommands,
              dismissedText != text else { return nil }
        return ComposerMentions.token(in: text, caret: caret)
    }

    static func movedCommandHighlight(_ highlight: Int, by offset: Int, count: Int, hasMarkedText: Bool) -> Int? {
        guard count > 0, !hasMarkedText else { return nil }
        return min(max(highlight + offset, 0), count - 1)
    }

    static func keptCommandHighlight(on command: ProviderComposerCommand?, in matches: [ProviderComposerCommand]) -> Int {
        command.flatMap { command in matches.firstIndex { $0.name == command.name } } ?? 0
    }
}
