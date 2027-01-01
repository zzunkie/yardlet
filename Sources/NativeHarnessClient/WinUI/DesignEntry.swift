import Foundation
import UWP
import WinUI

@MainActor
final class DesignEntry {
    enum Kind { case standard, search, secure }

    let view = StackPanel()
    let input: WinUI.Control
    var onChange: @MainActor (String) -> Void = { _ in }
    private let frame = Border()
    private let problem = TextBlock()
    private let keyLabel: TextBlock?
    private let open: TextBox?
    private let secret: PasswordBox?
    private var state = WindowsDesignFieldState()

    var text: String {
        get { open?.text ?? secret?.password ?? "" }
        set {
            guard newValue != text else { return }
            open?.text = newValue
            secret?.password = newValue
        }
    }

    var isEnabled: Bool {
        get { state.isEnabled }
        set {
            state.isEnabled = newValue
            input.isEnabled = newValue
            frame.opacity = newValue ? 1 : WindowsDesignFieldState.disabledShare
            draw()
        }
    }

    init(_ name: String, kind: Kind = .standard, hint: String? = nil, key: String? = nil) {
        if kind == .secure {
            let field = PasswordBox()
            field.placeholderText = hint ?? name
            open = nil
            secret = field
            input = field
        } else {
            let field = TextBox()
            field.placeholderText = hint ?? name
            DroppedWords.take(on: field)
            field.selectionHighlightColor = WindowsTheme.selection.brush
            open = field
            secret = nil
            input = field
        }
        keyLabel = key.map { DesignParts.words($0, size: DesignParts.captionSize, weight: 400) }
        ComposerParts.styleBare(input)
        input.fontSize = DesignParts.wordSize
        input.minHeight = 0
        input.verticalAlignment = .center
        input.useSystemFocusVisuals = false
        try? AutomationProperties.setName(input, name)
        view.spacing = 5
        place(kind)
        follow()
        draw()
    }

    private func place(_ kind: Kind) {
        let isSearch = kind == .search, height = Double(DesignMetrics.button)
        frame.background = (isSearch ? DesignPartColors.search : DesignPartColors.field).brush
        frame.borderThickness = DesignParts.even(Double(DesignFieldMetrics.focusedBorder))
        frame.backgroundSizing = .outerBorderEdge
        frame.cornerRadius = ConversationStyle.corners(isSearch ? height / 2 : Double(DesignRadiusMetrics.row))
        frame.minHeight = height
        frame.padding = DesignParts.sides(Double(DesignFieldMetrics.side) - 1, 1)
        let row = Grid()
        row.columnSpacing = 7
        SidebarStyle.columns(row, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        if isSearch {
            let sign = DesignParts.sign("\u{E721}", size: DesignParts.captionSize)
            sign.foreground = WindowsTheme.secondaryText.brush
            sign.isHitTestVisible = false
            row.children.append(sign)
        } else {
            input.margin = DesignParts.sides(-row.columnSpacing, 0, 0, 0)
        }
        try? Grid.setColumn(input, 1)
        row.children.append(input)
        if let keyLabel {
            keyLabel.foreground = WindowsTheme.secondaryText.brush
            keyLabel.isHitTestVisible = false
            try? AutomationProperties.setAccessibilityView(keyLabel, .raw)
            try? Grid.setColumn(keyLabel, 2)
            row.children.append(keyLabel)
        }
        frame.child = row
        problem.fontSize = DesignParts.captionSize
        problem.foreground = WindowsTheme.bad.brush
        problem.textWrapping = .wrap
        problem.margin = DesignParts.sides(2, 0, 0, 0)
        problem.visibility = .collapsed
        view.children.append(frame)
        view.children.append(problem)
        guard isSearch else { return }
        frame.sizeChanged.addHandler { sender, change in
            guard let frame = sender as? Border, let change else { return }
            frame.cornerRadius = ConversationStyle.corners(Double(change.newSize.height) / 2)
        }
    }

    private func follow() {
        open?.textChanged.addHandler { [weak self] _, _ in self?.changed() }
        secret?.passwordChanged.addHandler { [weak self] _, _ in self?.changed() }
        input.gotFocus.addHandler { [weak self] _, _ in self?.show { $0.isFocused = true } }
        input.lostFocus.addHandler { [weak self] _, _ in self?.show { $0.isFocused = false } }
        frame.pointerEntered.addHandler { [weak self] _, _ in self?.show { $0.isHovered = true } }
        frame.pointerExited.addHandler { [weak self] _, _ in self?.show { $0.isHovered = false } }
        frame.tapped.addHandler { [weak self] _, _ in
            guard let self, self.isEnabled, self.input.focusState == .unfocused else { return }
            WindowKeyboard.give(.pointer, to: self.input)
        }
    }

    func refuse(_ words: String?) {
        let words = words ?? ""
        guard words != WholeWords.plain(problem.text) else { return }
        WholeWords.show(words, in: problem)
        problem.visibility = words.isEmpty ? .collapsed : .visible
        try? AutomationProperties.setHelpText(input, words)
        try? AutomationProperties.setIsDataValidForForm(input, words.isEmpty)
        show { $0.isRefused = !words.isEmpty }
        if !words.isEmpty { ScreenReader.say(words, from: input) }
    }

    private func changed() {
        let text = text
        keyLabel?.visibility = text.isEmpty ? .visible : .collapsed
        onChange(text)
    }

    private func show(_ change: (inout WindowsDesignFieldState) -> Void) {
        let before = state.line
        change(&state)
        if state.line != before { draw() }
    }

    private func draw() { draw(state.line) }

    func draw(_ line: WindowsDesignFieldState.Line) {
        frame.borderBrush = DesignPartColors.fieldLine(line).brush
    }
}
