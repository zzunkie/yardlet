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
        var firstHeadingGap: Double = 2
        var headingBelow: Double = 2
        var gap: Double = 2
        var radius: Double = 7

        static let composer = Look(inset: 9, headingWeight: 600, headingGap: 8)
        static let palette = Look(inset: 12, headingWeight: 500, headingGap: 10)
        static let designPalette = Look(inset: 11, headingWeight: 500, headingGap: 9, firstHeadingGap: 9, headingBelow: 4, gap: 1,
                                        radius: Double(DesignCommandPaletteMetrics.rowRadius))
    }

    private static let wordsMargin = Thickness(left: 8, top: 8, right: 8, bottom: 8)
    private static let step = 24
    private static let near = 300.0
    let view = Border()
    private let scroller = ScrollViewer()
    private let rows = StackPanel()
    private var choices: [(name: String, button: Button, fill: Border, mark: (@MainActor (Bool) -> Void)?)] = []
    private var waiting: [@MainActor () -> Void] = []
    private var said: String?
    private var highlighted: Int?
    private let look: Look

    init(name: String, height: Double? = 240, look: Look = .composer) {
        self.look = look
        rows.spacing = look.gap
        if let height { scroller.maxHeight = height }
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        scroller.isTabStop = false
        scroller.content = rows
        view.child = scroller
        view.margin = Thickness(left: 10, top: 8, right: 10, bottom: 0)
        view.visibility = .collapsed
        try? AutomationProperties.setName(view, name)
        scroller.viewChanged.addHandler { [weak self] _, _ in
            guard let self, self.scroller.verticalOffset > self.scroller.scrollableHeight - Self.near else { return }
            _ = self.build(upTo: self.choices.count + Self.step)
        }
    }

    func clear(isShown: Bool) {
        rows.children.clear()
        choices = []
        waiting = []
        highlighted = nil
        if !isShown { said = nil }
        view.visibility = isShown ? .visible : .collapsed
    }

    func say(_ value: String, isError: Bool = false) {
        let words = isError ? SettingsGroup.prose(value) : SettingsGroup.text(value)
        words.margin = Self.wordsMargin
        if isError {
            words.foreground = ComposerParts.red.brush
        }
        rows.children.append(words)
    }

    func sayBusy(_ value: String) {
        let row = ConversationStyle.line(ConversationStyle.spinner(size: 14), SettingsGroup.text(value), spacing: 8)
        row.margin = Self.wordsMargin
        rows.children.append(row)
    }

    func addHeading(_ value: String) {
        guard isBuilding else { return waiting.append { [weak self] in self?.appendHeading(value) } }
        appendHeading(value)
    }

    func add(_ content: @autoclosure @escaping @MainActor () -> UIElement, name: String, detail: String, inset: Double = 7,
             mark: (@MainActor (Bool) -> Void)? = nil, choose: @escaping @MainActor () -> Void) {
        guard isBuilding else {
            return waiting.append { [weak self] in
                self?.append(content(), name: name, detail: detail, inset: inset, mark: mark, choose: choose)
            }
        }
        append(content(), name: name, detail: detail, inset: inset, mark: mark, choose: choose)
    }

    private var isBuilding: Bool { waiting.isEmpty && choices.count < Self.step }

    private func build(upTo count: Int) -> Bool {
        guard choices.count < count, !waiting.isEmpty else { return false }
        var built = 0
        while choices.count < count, built < waiting.count {
            waiting[built]()
            built += 1
        }
        waiting.removeFirst(built)
        return true
    }

    private func appendHeading(_ value: String) {
        let heading = SettingsGroup.text(value)
        heading.fontWeight = UWP.FontWeight(weight: look.headingWeight)
        heading.margin = Thickness(left: look.inset, top: choices.isEmpty ? look.firstHeadingGap : look.headingGap,
                                   right: look.inset, bottom: look.headingBelow)
        try? AutomationProperties.setHeadingLevel(heading, .level3)
        rows.children.append(heading)
    }

    private func append(_ content: UIElement, name: String, detail: String, inset: Double,
                        mark: (@MainActor (Bool) -> Void)?, choose: @escaping @MainActor () -> Void) {
        let fill = Border()
        fill.cornerRadius = ComposerParts.corners(look.radius)
        fill.padding = Thickness(left: look.inset, top: inset, right: look.inset, bottom: inset)
        fill.background = ComposerParts.clear
        fill.child = content
        let button = Button()
        ComposerParts.styleFlat(button, radius: look.radius)
        button.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        button.horizontalAlignment = .stretch
        button.horizontalContentAlignment = .stretch
        button.content = fill
        button.isTabStop = false
        button.allowFocusOnInteraction = false
        try? AutomationProperties.setName(button, name)
        try? AutomationProperties.setHelpText(button, detail)
        button.click.addHandler { _, _ in choose() }
        choices.append((name, button, fill, mark))
        rows.children.append(button)
    }

    func highlight(_ index: Int, bringsIntoView: Bool = false) {
        if let highlighted, choices.indices.contains(highlighted) {
            choices[highlighted].fill.background = ComposerParts.clear
            if highlighted != index { choices[highlighted].mark?(false) }
        }
        let moves = highlighted != nil && highlighted != index
        highlighted = index
        if index >= choices.count, build(upTo: index + Self.step) { try? rows.updateLayout() }
        guard choices.indices.contains(index) else { return }
        choices[index].fill.background = WindowsTheme.selectedFill.brush
        choices[index].mark?(true)
        if bringsIntoView { try? choices[index].button.startBringIntoView() }
        guard moves || said != choices[index].name else { return }
        said = choices[index].name
        ScreenReader.say(choices[index].name, from: choices[index].button)
    }
}
