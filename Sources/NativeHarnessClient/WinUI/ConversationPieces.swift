import Foundation
import UWP
import WinUI

@MainActor
final class ConversationPieces {
    private struct Piece {
        let source: any Equatable
        let element: UIElement
        let texts: FindableTexts
        var message: ConversationAgentMessage? = nil
    }

    private var kept: [String: Piece] = [:]
    private var used: [String: Piece] = [:]

    func element<Source: Equatable>(_ id: String, from source: Source,
                                    make: (FindableTexts) -> UIElement?) -> (element: UIElement, texts: FindableTexts)? {
        let id = unused(id)
        if let piece = kept[id], piece.source as? Source == source {
            used[id] = piece
            return (piece.element, piece.texts)
        }
        let texts = FindableTexts()
        guard let element = make(texts) else { return nil }
        used[id] = Piece(source: source, element: element, texts: texts)
        return (element, texts)
    }

    func message(_ item: ConversationItem, text: String, isCommentary: Bool, isStreaming: Bool,
                 harness: HarnessKind, runInTerminal: (@MainActor (String) -> Void)? = nil) -> ConversationAgentMessage {
        let id = unused("message:" + item.id)
        let label = ConversationAgentMessage.label(item, isCommentary: isCommentary)
        let message: ConversationAgentMessage
        if let piece = kept[id], piece.source as? String == label, let kept = piece.message {
            message = kept
            message.show(text, isStreaming: isStreaming)
        } else {
            message = ConversationAgentMessage(text, label: label, isStreaming: isStreaming, harness: harness,
                                               runInTerminal: runInTerminal)
        }
        used[id] = Piece(source: label, element: message.view, texts: message.texts, message: message)
        return message
    }

    func finishDrawing() {
        kept = used
        used = [:]
    }

    func forget() {
        kept = [:]
    }

    private func unused(_ id: String) -> String {
        var id = id
        while used[id] != nil { id += "+" }
        return id
    }
}

@MainActor
final class ConversationAgentMessage {
    let view = Grid()
    let texts: FindableTexts
    private let copy: Button
    private let markdown: GrowingMarkdown
    private let shown: Shown

    static func label(_ item: ConversationItem, isCommentary: Bool) -> String {
        var words: [String] = []
        if isCommentary { words.append(L10n.string("Commentary")) }
        if item.isSummary { words.append(L10n.string("Summarized")) }
        return words.joined(separator: " · ")
    }

    init(_ text: String, label: String, isStreaming: Bool, harness: HarnessKind,
         runInTerminal: (@MainActor (String) -> Void)?) {
        let dialect = TranscriptMarkdownDialect(messagesOf: harness)
        let shown = Shown(text)
        self.shown = shown
        texts = FindableTexts()
        markdown = GrowingMarkdown(text, dialect: dialect, texts: texts, run: runInTerminal)
        copy = ConversationStyle.copyButton(L10n.string("Copy response")) { dialect.copyText(shown.text) }
        copy.visibility = isStreaming ? .collapsed : .visible
        let body = StackPanel()
        body.spacing = 4
        if !label.isEmpty {
            body.children.append(ConversationStyle.text(label, size: ConversationStyle.captionSize, tone: .secondary))
        }
        body.children.append(markdown.view)
        let stack = StackPanel()
        stack.spacing = 8
        stack.children.append(body)
        stack.children.append(copy)
        view.background = ConversationStyle.clear.brush
        view.children.append(stack)
        ConversationStyle.revealOnHover(copy, in: view)
        try? AutomationProperties.setName(view, harness.displayName)
    }

    func show(_ text: String, isStreaming: Bool) {
        copy.visibility = isStreaming ? .collapsed : .visible
        guard text != shown.text else { return }
        shown.text = text
        markdown.show(text)
    }

    private final class Shown {
        var text: String
        init(_ text: String) { self.text = text }
    }
}
