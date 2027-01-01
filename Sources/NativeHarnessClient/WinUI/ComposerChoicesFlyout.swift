import UWP
import WinUI

@MainActor
struct ComposerChoicesFlyout {
    private static var width: Double { TextScale.shared.value.width(230, holding: 13, atMost: 420) }

    var title: String
    var glyph: String?
    var value: String?
    var about: String?
    var selector: ProviderCapabilitySelector?
    var explanation: String?
    var canChoose: Bool
    var appliesNextTurn = false

    init(_ selector: ProviderCapabilitySelector, canChoose: Bool) {
        title = selector.name
        self.selector = selector
        self.canChoose = canChoose
    }

    init(_ permission: ComposerPermissionSlot) {
        title = L10n.string("Permissions")
        glyph = ComposerParts.Glyph.shield
        value = permission.title
        canChoose = permission.canChoose
        if permission.showsChoices {
            selector = permission.selector
            about = permission.selector?.description
            appliesNextTurn = permission.appliesNextTurn && ComposerLook.shown.isDesign
        } else {
            explanation = permission.explanation?.text
        }
    }

    func make(pick: @escaping @MainActor (_ value: String) -> Void) -> Flyout {
        let content = StackPanel()
        content.width = Self.width
        ListKeys.moveRows(in: content)
        content.children.append(header())
        if glyph != nil { content.children.append(line()) }
        if let about, !about.isEmpty {
            let words = Self.gray(about)
            words.margin = Thickness(left: 0, top: 0, right: 0, bottom: 6)
            content.children.append(words)
        }
        var chosen: Button?
        for choice in selector?.choices ?? [] {
            let isChosen = choice.value == selector?.currentValue
            let row = row(choice, isChosen: isChosen)
            let value = choice.value
            row.click.addHandler { _, _ in pick(value) }
            content.children.append(row)
            if isChosen { chosen = row }
        }
        if let explanation {
            content.children.append(Self.note(explanation, glyph: ConversationStyle.Glyph.info))
        } else if !canChoose {
            content.children.append(resumeNotice())
        } else if appliesNextTurn {
            let words = Self.gray(L10n.string("Changes apply from the next turn"))
            words.margin = Thickness(left: 0, top: 8, right: 0, bottom: 12)
            content.children.append(words)
        }
        if explanation == nil { content.margin = Thickness(left: 0, top: 0, right: 0, bottom: -11) }
        let flyout = Flyout()
        InterfaceFonts.shared.fill(flyout, with: content)
        flyout.opened.addHandler { _, _ in _ = try? chosen?.focus(.programmatic) }
        return flyout
    }

    private func header() -> Grid {
        let header = Grid()
        header.columnSpacing = 8
        SidebarStyle.columns(header, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        header.margin = Thickness(left: 0, top: 0, right: 0, bottom: 8)
        if let glyph { header.children.append(ComposerParts.glyph(glyph, size: 13)) }
        let name = ComposerParts.label(title, color: WindowsTheme.text, weight: 600)
        try? Grid.setColumn(name, 1)
        header.children.append(name)
        if let value {
            let now = ComposerParts.label(value, size: 12)
            now.maxWidth = Self.width / 2
            try? Grid.setColumn(now, 2)
            header.children.append(now)
        }
        return header
    }

    private func line() -> Border {
        let line = Border()
        line.height = 1
        line.background = WindowsTheme.separator.brush
        line.margin = Thickness(left: 0, top: 0, right: 0, bottom: 8)
        return line
    }

    private func row(_ choice: ProviderCapabilityChoice, isChosen: Bool) -> Button {
        let words = StackPanel()
        words.spacing = 2
        words.verticalAlignment = .center
        words.children.append(ComposerParts.label(choice.name, color: WindowsTheme.text, weight: 400))
        let description = choice.description ?? ""
        if !description.isEmpty { words.children.append(Self.gray(description)) }
        let content = Grid()
        content.columnSpacing = 8
        SidebarStyle.columns(content, [SidebarStyle.star, SidebarStyle.auto])
        content.children.append(words)
        if isChosen {
            let check = ComposerParts.glyph(ConversationStyle.Glyph.check, size: 11, color: WindowsTheme.text)
            try? Grid.setColumn(check, 1)
            content.children.append(check)
        }
        let row = Button()
        ComposerParts.styleFlat(row)
        row.content = content
        row.horizontalAlignment = .stretch
        row.horizontalContentAlignment = .stretch
        SidebarStyle.least(32, of: row)
        row.padding = Thickness(left: 8, top: 6, right: 8, bottom: 6)
        row.margin = Thickness(left: -8, top: 0, right: -8, bottom: 0)
        row.isEnabled = canChoose || isChosen
        if !row.isEnabled { row.opacity = 0.5 }
        try? AutomationProperties.setName(row, choice.name)
        if !description.isEmpty { try? AutomationProperties.setHelpText(row, description) }
        if isChosen { try? AutomationProperties.setItemStatus(row, L10n.string("Selected")) }
        return row
    }

    private func resumeNotice() -> Border {
        let notice = Border()
        notice.child = Self.note(L10n.string("Resume the task to change live settings."), glyph: ComposerParts.Glyph.pause)
        notice.background = WindowsTheme.subtleFill.brush
        notice.cornerRadius = ComposerParts.corners(7)
        notice.padding = Thickness(left: 8, top: 7, right: 8, bottom: 7)
        notice.margin = Thickness(left: -8, top: 4, right: -8, bottom: 0)
        return notice
    }

    private static func note(_ words: String, glyph: String) -> Grid {
        let note = Grid()
        note.columnSpacing = 8
        SidebarStyle.columns(note, [SidebarStyle.auto, SidebarStyle.star])
        note.children.append(ComposerParts.glyph(glyph, size: 12))
        let text = gray(words)
        try? Grid.setColumn(text, 1)
        note.children.append(text)
        return note
    }

    private static func gray(_ words: String) -> TextBlock {
        ConversationStyle.prose(words, size: 12, tone: .secondary, selectable: false)
    }
}
