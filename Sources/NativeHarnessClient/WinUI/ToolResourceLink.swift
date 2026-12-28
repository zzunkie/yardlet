import Foundation
import UWP
import WinUI

@MainActor
enum ToolResourceLink {
    static func view(_ link: CodexMCPResultProjection.ResourceLink, links: ConversationLinks) -> UIElement {
        let url = link.openableURL
        let isFile = url.map { ConversationLinkKind($0) == .file } ?? false
        let mark = ConversationStyle.icon(isFile ? "\u{E8A5}" : "\u{E71B}", size: 11)
        mark.verticalAlignment = .top
        mark.margin = Thickness(left: 0, top: 3, right: 0, bottom: 0)
        let name = links.text(link.label, to: url, size: 12.5, color: WindowsTheme.accentText)
        name.fontWeight = UWP.FontWeight(weight: 500)
        name.verticalAlignment = .center
        try? ToolTipService.setToolTip(name, link.uri)
        var title: [(element: UIElement, shrinks: Bool)] = [(name, true)]
        if let mimeType = link.mimeType {
            let kind = ConversationStyle.text(mimeType, size: 11, tone: .tertiary, selectable: false, wraps: false)
            kind.verticalAlignment = .center
            title.append((kind, false))
        }
        let words = StackPanel()
        words.spacing = 2
        words.children.append(ConversationWorkLines.wordsRow(title))
        if let description = link.description {
            let text = ConversationStyle.prose(description, size: 12, tone: .secondary)
            text.maxLines = 4
            text.textTrimming = .characterEllipsis
            words.children.append(text)
        }
        if link.uri != link.label, !link.uri.isEmpty {
            let address = ConversationStyle.text(link.uri, size: 11, tone: .secondary)
            address.fontFamily = ConversationStyle.codeFont()
            address.maxLines = 3
            address.textTrimming = .characterEllipsis
            words.children.append(address)
        }
        let row = Grid()
        row.columnSpacing = 6
        for width in [GridLength(value: 14, gridUnitType: .pixel), GridLength(value: 1, gridUnitType: .star)] {
            let column = ColumnDefinition()
            column.width = width
            row.columnDefinitions.append(column)
        }
        row.children.append(mark)
        try? Grid.setColumn(words, 1)
        row.children.append(words)
        return row
    }
}
