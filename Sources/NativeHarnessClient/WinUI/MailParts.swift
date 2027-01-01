import Foundation
import UWP
import WinUI

@MainActor
enum MailParts {
    enum Glyph {
        static let mail = "\u{E715}"
        static let allInboxes = "\u{E81E}"
        static let openMail = "\u{E8C3}"
        static let star = "\u{E734}"
        static let starred = "\u{E735}"
        static let send = "\u{E724}"
        static let sendFilled = "\u{E725}"
        static let draft = "\u{E8A5}"
        static let archive = "\u{E7B8}"
        static let spam = "\u{F140}"
        static let trash = "\u{E74D}"
        static let label = "\u{E8EC}"
        static let folder = "\u{E8B7}"
        static let search = "\u{E721}"
        static let refresh = "\u{E72C}"
        static let write = "\u{E70F}"
        static let attachment = "\u{E723}"
        static let outside = "\u{E8A7}"
        static let restore = "\u{E7A7}"
        static let reply = "\u{E8CA}"
        static let replyAll = "\u{E8C2}"
        static let forward = "\u{E89C}"
        static let ask = "\u{E945}"
    }

    static func glyph(of role: MailFolderRole?, all: Bool, provider: MailProvider? = nil) -> String {
        guard let role else { return all ? Glyph.allInboxes : Glyph.search }
        return switch role {
        case .inbox: Glyph.mail
        case .starred: Glyph.star
        case .sent: Glyph.send
        case .drafts: Glyph.draft
        case .archive: Glyph.archive
        case .spam: Glyph.spam
        case .trash: Glyph.trash
        case .label: provider == .gmail || provider == nil ? Glyph.label : Glyph.folder
        }
    }

    static func sender(_ address: MailAddress, size: Double) -> Border {
        let tint = MailSenderMark.tint(of: address)
        let letter = TextBlock()
        letter.text = MailSenderMark.letter(of: address)
        letter.fontSize = max(10, size * 0.46)
        letter.isTextScaleFactorEnabled = false
        letter.fontWeight = UWP.FontWeight(weight: 600)
        letter.foreground = ComposerParts.white.brush
        letter.horizontalAlignment = .center
        letter.verticalAlignment = .center
        let circle = Border()
        circle.width = size
        circle.height = size
        circle.cornerRadius = ConversationStyle.corners(size / 2)
        circle.background = SolidColorBrush(.rgb(tint.red, tint.green, tint.blue))
        circle.verticalAlignment = .top
        circle.child = letter
        try? AutomationProperties.setAccessibilityView(circle, .raw)
        return circle
    }

    static func face(_ address: MailAddress, size: Double) -> Border {
        let circle = sender(address, size: size)
        circle.background = WindowsTheme.selectedFill.brush
        circle.verticalAlignment = .center
        if let letter = circle.child as? TextBlock {
            letter.fontSize = max(10, size * 0.38)
            letter.foreground = WindowsTheme.text.brush
        }
        return circle
    }

    static func dressCard(_ card: Border, radius: Double) {
        card.background = WindowsTheme.cardFill.brush
        card.borderBrush = WindowsTheme.quietEdge.brush
        card.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        card.backgroundSizing = .outerBorderEdge
        card.cornerRadius = ConversationStyle.corners(radius)
    }

    static func widths(of parts: [FrameworkElement]) -> [Double] {
        parts.map { part in
            guard part.visibility == .visible else { return 0 }
            try? part.measure(.init(width: .infinity, height: .infinity))
            return Double(part.desiredSize.width)
        }
    }

    static func iconButton(_ glyph: String, name: String, size: Double = 13, side: Double = 30,
                           action: @escaping @MainActor () -> Void) -> Button {
        let button = ComposerParts.iconButton(glyph, name: name, size: size, foreground: WindowsTheme.text,
                                              fill: nil, radius: 15, side: side)
        button.click.addHandler { _, _ in action() }
        return button
    }

    static func change(_ button: Button, glyph: String, name: String) {
        (button.content as? FontIcon)?.glyph = glyph
        try? AutomationProperties.setName(button, name)
        try? ToolTipService.setToolTip(button, name)
    }

    static func attachment(_ name: String, size: Int?) -> StackPanel {
        let look = MailLook.current
        let title = ComposerParts.label(name, size: look.fileSize, color: WindowsTheme.text, weight: look.isDesign ? 500 : 400)
        var parts: [FrameworkElement] = [ComposerParts.glyph(Glyph.attachment, size: 11), title]
        if let size {
            parts.append(ComposerParts.label(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file),
                                             size: look.fileSize, weight: 400))
        }
        let line = ConnectorSetupParts.line(spacing: 6, parts)
        guard look.isDesign else { return line }
        title.maxWidth = TextScale.shared.value.width(190, holding: look.fileSize, atMost: 320)
        try? ToolTipService.setToolTip(title, name)
        line.background = WindowsTheme.hoverFill.brush
        line.cornerRadius = ConversationStyle.corners(look.fileRadius)
        line.padding = Thickness(left: 12, top: 6, right: 12, bottom: 6)
        line.horizontalAlignment = .left
        return line
    }

    static func attachmentButton(_ file: MailAttachment, picture: URL?, action: @escaping @MainActor () -> Void) -> Button {
        let look = MailLook.current
        let button = Button()
        if look.isDesign {
            ComposerParts.styleFlat(button, rest: WindowsTheme.hoverFill.brush, pointerOver: WindowsTheme.selectedFill.brush,
                                    radius: look.fileRadius)
        } else {
            ComposerParts.styleFlat(button, rest: WindowsTheme.subtleFill.brush, radius: 10)
        }
        button.padding = Thickness(left: 6, top: 6, right: look.isDesign ? 12 : 10, bottom: 6)
        let name = ComposerParts.label(file.name, size: look.fileSize, color: WindowsTheme.text, weight: 500)
        name.maxWidth = 220
        let size = ComposerParts.label(MailAttachmentFiles.sizeText(file), size: look.isDesign ? look.fileSize : 12, weight: 400)
        if let picture, let bitmap = ConversationImages.bitmap(
            for: ConversationPicture(key: picture.absoluteString, name: file.name, source: .url(picture)), width: 312, height: 216) {
            let image = Image()
            image.source = bitmap
            image.stretch = .uniformToFill
            let frame = Border()
            frame.width = 156
            frame.height = 108
            frame.cornerRadius = ComposerParts.corners(8)
            frame.child = image
            name.maxWidth = 156
            button.content = ConnectorSetupParts.column(spacing: 4, [frame, ConnectorSetupParts.line(spacing: 6, [name, size])])
        } else {
            let sign = ComposerParts.glyph(Glyph.attachment, size: 14)
            button.content = ConnectorSetupParts.line(spacing: look.isDesign ? 9 : 8, [look.isDesign ? plate(under: sign) : sign,
                                                                                       ConnectorSetupParts.column(spacing: 1, [name, size])])
        }
        try? AutomationProperties.setName(button, "\(file.name), \(MailAttachmentFiles.sizeText(file))")
        try? ToolTipService.setToolTip(button, file.name)
        button.click.addHandler { _, _ in action() }
        return button
    }

    private static func plate(under sign: FrameworkElement) -> Border {
        let plate = Border()
        SidebarStyle.leastSquare(30, of: plate)
        plate.background = WindowsTheme.selectedFill.brush
        plate.cornerRadius = ComposerParts.corners(8)
        sign.horizontalAlignment = .center
        plate.child = sign
        return plate
    }

    static func toolbar(_ leading: UIElement, _ trailing: [FrameworkElement], right: Double = 10) -> Border {
        let frame = Border()
        SidebarStyle.least(SidePanelParts.toolbarHeight, of: frame)
        frame.padding = Thickness(left: 16, top: 0, right: right, bottom: 0)
        frame.borderBrush = WindowsTheme.separator.brush
        frame.borderThickness = Thickness(left: 0, top: 0, right: 0, bottom: 1)
        let row = Grid()
        row.columnSpacing = 12
        SidebarStyle.columns(row, [SidebarStyle.star, SidebarStyle.auto])
        row.children.append(leading)
        let actions = ConnectorSetupParts.line(spacing: 2, trailing)
        actions.verticalAlignment = .center
        try? Grid.setColumn(actions, 1)
        row.children.append(actions)
        frame.child = row
        return frame
    }

    static func dress(_ button: Button, title: String, glyph: String? = nil, size: Double = 12.5, mark: Double = 12,
                      color: ThemeColor, height: Double, inset: Double) {
        let words = ComposerParts.label(title, size: size, color: color)
        if let glyph {
            button.content = ConnectorSetupParts.line(spacing: 6, [ComposerParts.glyph(glyph, size: mark, color: color), words])
        } else {
            button.content = words
        }
        SidebarStyle.least(height, of: button)
        button.padding = Thickness(left: inset, top: 0, right: inset, bottom: 0)
        button.verticalAlignment = .center
        try? AutomationProperties.setName(button, title)
    }

    static func sendButton(glyph: String? = nil, action: @escaping @MainActor () -> Void) -> Button {
        let title = L10n.string("Send"), button = ConversationStyle.prominentButton(title, action: action)
        dress(button, title: title, glyph: glyph, color: WindowsTheme.onAccent, height: 26, inset: 12)
        return button
    }

    static func rows(_ grid: Grid, _ heights: [GridLength]) {
        for height in heights {
            let row = RowDefinition()
            row.height = height
            grid.rowDefinitions.append(row)
        }
    }

    static func emptyPage(glyph: String, title: String, detail: String, action: Button? = nil, isLoading: Bool = false,
                          markSize: Double = 34, titleSize: Double = 15, titleWeight: UInt16 = 500, detailSize: Double = 13,
                          spacing: Double = 12) -> StackPanel {
        let heading = ConversationStyle.prose(title, size: titleSize)
        heading.fontWeight = UWP.FontWeight(weight: titleWeight)
        let words = ConversationStyle.prose(detail, size: detailSize, tone: .secondary)
        words.maxWidth = 380
        var parts: [FrameworkElement] = [ConversationStyle.icon(glyph, size: markSize), heading]
        if isLoading { parts.append(ConversationStyle.spinner(size: 16)) }
        parts.append(words)
        if let action { parts.append(action) }
        let stack = StackPanel()
        stack.spacing = spacing
        stack.margin = Thickness(left: 32, top: 32, right: 32, bottom: 32)
        stack.horizontalAlignment = .center
        stack.verticalAlignment = .center
        for block in [heading, words] { block.textAlignment = .center }
        for part in parts {
            part.horizontalAlignment = .center
            stack.children.append(part)
        }
        return stack
    }

    static func placeholder(glyph: String, title: String, detail: String, action: Button? = nil) -> StackPanel {
        let stack = SidePanelParts.emptyState(title: title, detail: detail, glyph: glyph)
        stack.spacing = 12
        stack.maxWidth = 380
        if let action {
            action.horizontalAlignment = .center
            stack.children.append(action)
        }
        return stack
    }
}
