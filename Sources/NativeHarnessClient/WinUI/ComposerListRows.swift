import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

enum ComposerListKey {
    case previous
    case next
    case complete
    case choose
    case dismiss

    init?(_ chord: WindowsKeyChord, in scope: WindowsShortcut.Scope, table: WindowsShortcutTable = .standard) {
        switch table.commands(for: chord, in: scope).first {
        case .previousSuggestion?, .palettePrevious?: self = .previous
        case .nextSuggestion?, .paletteNext?: self = .next
        case .complete?: self = .complete
        default:
            guard !chord.shift else { return nil }
            switch chord.key {
            case WindowsKeyChord.enter: self = .choose
            case WindowsKeyChord.escape: self = .dismiss
            default: return nil
            }
        }
    }

    @MainActor
    static func pressed(_ key: VirtualKey, in scope: WindowsShortcut.Scope) -> Self? {
        TaskKeys.chord(key).flatMap { Self($0, in: scope, table: WindowsShortcutPreferences.shared.table) }
    }
}

@MainActor
final class ComposerListRows {
    struct Look {
        var inset: Double
        var headingWeight: UInt16
        var headingGap: Double

        static let composer = Look(inset: 9, headingWeight: 600, headingGap: 8)
        static let palette = Look(inset: 12, headingWeight: 500, headingGap: 10)
    }

    private static let wordsMargin = Thickness(left: 8, top: 8, right: 8, bottom: 8)
    let view = Border()
    private let scroller = ScrollViewer()
    private let rows = StackPanel()
    private var choices: [(button: Button, fill: Border)] = []
    private var highlighted: Int?
    private let look: Look

    init(name: String, height: Double? = 240, look: Look = .composer) {
        self.look = look
        rows.spacing = 2
        if let height { scroller.maxHeight = height }
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        scroller.isTabStop = false
        scroller.content = rows
        view.child = scroller
        view.margin = Thickness(left: 10, top: 8, right: 10, bottom: 0)
        view.visibility = .collapsed
        try? AutomationProperties.setName(view, name)
    }

    func clear(isShown: Bool) {
        rows.children.clear()
        choices = []
        highlighted = nil
        view.visibility = isShown ? .visible : .collapsed
    }

    func say(_ value: String, isError: Bool = false) {
        let words = SettingsGroup.text(value)
        words.margin = Self.wordsMargin
        if isError {
            words.foreground = ComposerParts.red.brush
            words.isTextSelectionEnabled = true
        }
        rows.children.append(words)
    }

    func sayBusy(_ value: String) {
        let row = ConversationStyle.line(ConversationStyle.spinner(size: 14), SettingsGroup.text(value), spacing: 8)
        row.margin = Self.wordsMargin
        rows.children.append(row)
    }

    func addHeading(_ value: String) {
        let heading = SettingsGroup.text(value)
        heading.fontWeight = UWP.FontWeight(weight: look.headingWeight)
        heading.margin = Thickness(left: look.inset, top: choices.isEmpty ? 2 : look.headingGap, right: look.inset, bottom: 2)
        try? AutomationProperties.setHeadingLevel(heading, .level3)
        rows.children.append(heading)
    }

    func add(_ content: UIElement, name: String, detail: String, inset: Double = 7,
             choose: @escaping @MainActor () -> Void) {
        let fill = Border()
        fill.cornerRadius = ComposerParts.corners(7)
        fill.padding = Thickness(left: look.inset, top: inset, right: look.inset, bottom: inset)
        fill.background = ComposerParts.clear
        fill.child = content
        let button = Button()
        ComposerParts.styleFlat(button, radius: 7)
        button.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        button.horizontalAlignment = .stretch
        button.horizontalContentAlignment = .stretch
        button.content = fill
        button.isTabStop = false
        button.allowFocusOnInteraction = false
        try? AutomationProperties.setName(button, name)
        try? AutomationProperties.setHelpText(button, detail)
        button.click.addHandler { _, _ in choose() }
        choices.append((button, fill))
        rows.children.append(button)
    }

    func highlight(_ index: Int, bringsIntoView: Bool = false) {
        if let highlighted, choices.indices.contains(highlighted) {
            choices[highlighted].fill.background = ComposerParts.clear
        }
        highlighted = index
        guard choices.indices.contains(index) else { return }
        choices[index].fill.background = WindowsTheme.selectedFill.brush
        if bringsIntoView { try? choices[index].button.startBringIntoView() }
    }
}
