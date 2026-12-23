import Foundation
import UWP
import WinUI

@MainActor
enum SentAttachmentChips {
    static func view(_ chips: [CodexPromptChipContent]) -> UIElement {
        let rows = StackPanel()
        rows.spacing = 6
        rows.horizontalAlignment = .right
        for start in stride(from: 0, to: chips.count, by: 2) {
            let row = ConversationStyle.row(chips[start..<min(start + 2, chips.count)].map(chip), spacing: 6)
            row.horizontalAlignment = .right
            rows.children.append(row)
        }
        return rows
    }

    static func modes(_ titles: [String]) -> UIElement {
        let row = ConversationStyle.row(titles.map {
            ConversationStyle.text($0, size: 11, tone: .secondary, wraps: false)
        }, spacing: 8)
        row.margin = Thickness(left: 4, top: 0, right: 4, bottom: 0)
        row.horizontalAlignment = .right
        return row
    }

    private static func chip(_ content: CodexPromptChipContent) -> UIElement {
        let title = ConversationStyle.text(content.title, size: ConversationStyle.captionSize, selectable: false, wraps: false)
        title.maxWidth = 220
        title.textTrimming = .characterEllipsis
        var pieces: [UIElement] = [ConversationStyle.icon(glyph(of: content.kind), size: 11), title]
        if let detail = content.detail {
            pieces.append(ConversationStyle.text(detail, size: ConversationStyle.captionSize, tone: .tertiary,
                                                 selectable: false, wraps: false))
        }
        let row = ConversationStyle.row(pieces, spacing: 4)
        row.verticalAlignment = .center
        let chip = Border()
        chip.background = WindowsTheme.subtleFill.brush
        chip.borderBrush = WindowsTheme.separator.brush
        chip.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        chip.cornerRadius = ConversationStyle.corners(12)
        chip.padding = Thickness(left: 8, top: 0, right: 8, bottom: 0)
        chip.height = 24
        chip.child = row
        try? AutomationProperties.setName(chip, [content.title, content.detail].compactMap { $0 }.joined(separator: " "))
        try? ToolTipService.setToolTip(chip, content.help ?? content.title)
        return chip
    }

    private static func glyph(of kind: CodexPromptChipContent.Kind) -> String {
        switch kind {
        case .priorConversation: "\u{E81C}"
        case .folder: "\u{E8B7}"
        case .pastedText: "\u{E8E4}"
        case .image: ConversationStyle.Glyph.picture
        case .file: "\u{E7C3}"
        case .pullRequest, .mergeConflict: "\u{E8AB}"
        case .failingChecks: ConversationStyle.Glyph.error
        case .annotations: ConversationStyle.Glyph.edit
        case .comments: ConversationStyle.Glyph.message
        case .selections: "\u{E9B2}"
        }
    }
}
