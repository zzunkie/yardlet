import Foundation
import UWP
import WinUI

@MainActor
enum SentAttachmentChips {
    private static let widest: Double = 320
    private static let cornerRadius: Double = 12

    static func view(_ chips: [CodexPromptChipContent], links: ConversationLinks) -> UIElement {
        WrappingRow(spacing: 6, alignment: .right, chips.map { chip($0, links: links) }).view
    }

    static func modes(_ titles: [String]) -> UIElement {
        let row = ConversationStyle.row(titles.map {
            ConversationStyle.text($0, size: 11, tone: .secondary, wraps: false)
        }, spacing: 8)
        row.margin = Thickness(left: 4, top: 0, right: 4, bottom: 0)
        row.horizontalAlignment = .right
        return row
    }

    private static func chip(_ content: CodexPromptChipContent, links: ConversationLinks) -> FrameworkElement {
        let face = face(of: content), chip: FrameworkElement
        let name = [content.title, content.detail].compactMap { $0 }.joined(separator: " ")
        if let link = content.link.flatMap(links.target) {
            let button = ConversationStyle.plainButton(face, name: name) { links.open(link) }
            button.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
            button.cornerRadius = ConversationStyle.corners(cornerRadius)
            button.maxWidth = widest
            SidePanelParts.offerMenu(on: button) { links.menu(for: link, text: content.title) }
            chip = button
        } else {
            try? AutomationProperties.setName(face, name)
            chip = face
        }
        try? ToolTipService.setToolTip(chip, content.help ?? content.title)
        return chip
    }

    private static func face(of content: CodexPromptChipContent) -> Border {
        let title = ConversationStyle.text(content.title, size: ConversationStyle.captionSize, selectable: false, wraps: false)
        title.fontWeight = UWP.FontWeight(weight: 500)
        let mark = ConversationStyle.icon(glyph(of: content.kind), size: 10, brush: WindowsTheme.tertiaryText.brush)
        var pieces: [UIElement] = [mark, title]
        if let detail = content.detail {
            pieces.append(ConversationStyle.text(detail, size: ConversationStyle.captionSize, tone: .tertiary,
                                                 selectable: false, wraps: false))
        }
        let row = ConversationStyle.row(pieces, shortening: 1, spacing: 4)
        row.verticalAlignment = .center
        let chip = Border()
        chip.background = WindowsTheme.subtleFill.brush
        chip.borderBrush = WindowsTheme.separator.brush
        chip.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        chip.cornerRadius = ConversationStyle.corners(cornerRadius)
        chip.padding = Thickness(left: 8, top: 0, right: 8, bottom: 0)
        SidebarStyle.least(24, of: chip)
        chip.maxWidth = widest
        chip.child = row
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
