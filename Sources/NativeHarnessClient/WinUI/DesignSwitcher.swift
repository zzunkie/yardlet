import Foundation
import UWP
import WinUI

@MainActor
enum DesignChoiceParts {
    static func choice(named name: String, options: [(value: String, title: String)], selected: String,
                       pick: @escaping @MainActor (String) -> Void) -> Button {
        let button = Button(), row = StackPanel()
        DesignParts.dress(button, as: .plain)
        DesignParts.shape(button, .small)
        button.padding = DesignParts.sides(12, 1, 10)
        row.orientation = .horizontal
        row.spacing = 7
        let title = options.first { $0.value == selected }?.title ?? ""
        let words = DesignParts.words(title, weight: 500)
        words.maxWidth = TextScale.shared.value.width(220, holding: DesignParts.wordSize)
        row.children.append(words)
        row.children.append(DesignParts.sign(ComposerParts.Glyph.chevronDown, size: Double(DesignSplitButtonMetrics.chevron)))
        button.content = row
        try? AutomationProperties.setName(button, name)
        ComposerParts.showValue(title, of: button)
        SettingsGroup.offer(options, selected: selected, on: button, title: words, pick: pick)
        if let menu = button.flyout as? MenuFlyout { DesignMenus.dress(menu) }
        return button
    }

    static func checkBox(_ title: String, isOn: Bool = false) -> CheckBox {
        let box = CheckBox()
        box.content = words(title)
        box.isChecked = isOn
        box.minWidth = 0
        box.cornerRadius = ConversationStyle.corners(Double(DesignMarkMetrics.checkRadius))
        try? AutomationProperties.setName(box, title)
        DesignParts.ring(around: box)
        return box
    }

    static func radio(_ title: String, in group: String, isOn: Bool = false) -> RadioButton {
        let button = RadioButton()
        button.content = words(title)
        button.groupName = group
        button.isChecked = isOn
        button.minWidth = 0
        try? AutomationProperties.setName(button, title)
        DesignParts.ring(around: button)
        return button
    }

    private static func words(_ title: String) -> TextBlock {
        let words = DesignParts.words(title, weight: 400)
        words.textWrapping = .wrap
        words.maxLines = 0
        return words
    }

    static func radioMark(isOn: Bool) -> Grid {
        typealias Mark = DesignMarkMetrics
        let mark = Grid(), rim = Ellipse()
        mark.width = Double(Mark.size)
        mark.height = Double(Mark.size)
        mark.verticalAlignment = .center
        rim.fill = (isOn ? WindowsTheme.primaryActionFill : ConversationStyle.clear).brush
        rim.stroke = DesignPartColors.edge.brush
        rim.strokeThickness = isOn ? 0 : Double(Mark.border)
        mark.children.append(rim)
        if isOn {
            let dot = Ellipse()
            dot.width = Double(Mark.radioDot)
            dot.height = Double(Mark.radioDot)
            dot.fill = WindowsTheme.primaryActionForeground.brush
            mark.children.append(dot)
        }
        try? AutomationProperties.setAccessibilityView(mark, .raw)
        return mark
    }
}

@MainActor
final class DesignSwitcher {
    let view = Border()
    private let name: String
    private let options: [(value: String, title: String)]
    private let pick: @MainActor (String) -> Void
    private let segments: Border
    private let choice: Button
    private var whole: Double = 0
    private var room = Double.infinity
    private(set) var selected: String
    private(set) var showsSegments = true

    private static let look = ChoiceSegments.Look(
        partHeight: Double(DesignSegmentMetrics.height), inset: Double(DesignSegmentMetrics.padding), spacing: 0,
        side: Double(DesignSegmentMetrics.side), wordSize: DesignParts.wordSize,
        trackRadius: Double(DesignSegmentMetrics.radius + DesignSegmentMetrics.padding),
        partRadius: Double(DesignSegmentMetrics.radius), track: DesignPartColors.track, plate: DesignPartColors.lifted,
        line: DesignPartColors.plateLine, boldensChosen: true)

    var isEnabled = true {
        didSet {
            guard isEnabled != oldValue else { return }
            for part in ChoiceSegments.parts(in: segments) { part.button.isEnabled = isEnabled }
            choice.isEnabled = isEnabled
            segments.opacity = isEnabled ? 1 : DesignButtonMetrics.disabledOpacity
        }
    }

    init(named name: String, options: [(value: String, title: String)], selected: String,
         pick: @escaping @MainActor (String) -> Void) {
        self.name = name
        self.options = options
        self.selected = selected
        self.pick = pick
        let chosen = Chosen()
        let track = ChoiceSegments.make(named: name, options: options, selected: selected, look: Self.look) { chosen.pick?($0) }
        segments = track as? Border ?? Border()
        choice = DesignChoiceParts.choice(named: name, options: options, selected: selected) { chosen.pick?($0) }
        view.horizontalAlignment = .left
        view.verticalAlignment = .center
        view.child = segments
        chosen.pick = { [weak self] in self?.picked($0) }
        let parts = ChoiceSegments.parts(in: segments)
        for (index, part) in parts.enumerated() {
            DesignParts.ring(around: part.button)
            try? AutomationProperties.setPositionInSet(part.button, Int32(index + 1))
            try? AutomationProperties.setSizeOfSet(part.button, Int32(parts.count))
        }
        keepOneStop()
        segments.previewKeyDown.addHandler { [weak self] _, args in
            guard let args, let step = Self.step(args), self?.move(by: step) == true else { return }
            args.handled = true
        }
        segments.loaded.addHandler { [weak self] _, _ in self?.fit() }
        TextScale.shared.follow(self) { [weak self] in self?.measureAgain() }
    }

    private final class Chosen {
        var pick: (@MainActor (String) -> Void)?
    }

    func follow(_ place: FrameworkElement, less taken: Double = 0) {
        place.sizeChanged.addHandler { [weak self] _, change in
            guard let change, change.newSize.width != change.previousSize.width else { return }
            self?.fit(in: Double(change.newSize.width) - taken)
        }
    }

    func fit(in room: Double) {
        self.room = room
        fit()
    }

    func choose(_ value: String) {
        guard value != selected, let index = options.firstIndex(where: { $0.value == value }) else { return }
        selected = value
        _ = ChoiceSegments.choose(index, in: segments)
        _ = SettingsGroup.choose(index, in: choice)
        keepOneStop()
    }

    private func picked(_ value: String) {
        guard value != selected else { return }
        choose(value)
        pick(value)
    }

    private func fit() {
        if showsSegments {
            let widths = ChoiceSegments.parts(in: segments).map { Double($0.holder.desiredSize.width) }
            whole = widths.contains(0) ? 0 : WindowsDesignRoom.whole(parts: widths)
        }
        guard whole > 0 else { return }
        show(segments: WindowsDesignRoom.fits(whole, in: room))
    }

    private func measureAgain() {
        whole = 0
        show(segments: true)
        try? view.updateLayout()
        fit()
    }

    private func show(segments isWide: Bool) {
        guard isWide != showsSegments else { return }
        let held = isWide ? choice.focusState != .unfocused : ChoiceSegments.parts(in: segments).contains {
            $0.button.focusState != .unfocused
        }
        showsSegments = isWide
        view.child = isWide ? segments : choice
        guard held else { return }
        try? view.updateLayout()
        WindowKeyboard.give(to: isWide ? chosenButton ?? choice : choice)
    }

    private var chosenIndex: Int? { options.firstIndex { $0.value == selected } }

    private var chosenButton: Button? {
        let parts = ChoiceSegments.parts(in: segments)
        return chosenIndex.flatMap { parts.indices.contains($0) ? parts[$0].button : nil } ?? parts.first?.button
    }

    private func keepOneStop() {
        let stop = chosenIndex ?? 0
        for (index, part) in ChoiceSegments.parts(in: segments).enumerated() {
            part.button.isTabStop = index == stop || part.button.focusState != .unfocused
        }
    }

    private static func step(_ args: KeyRoutedEventArgs) -> Int? {
        guard args.key == .left || args.key == .right,
              !TaskKeys.isControlDown, !TaskKeys.isShiftDown, !TaskKeys.isAltDown else { return nil }
        return args.key == .left ? -1 : 1
    }

    private func move(by step: Int) -> Bool {
        guard isEnabled, let index = chosenIndex,
              let next = WindowsDesignRoom.next(from: index, by: step, of: options.count) else { return false }
        picked(options[next].value)
        guard let button = chosenButton else { return true }
        button.isTabStop = true
        _ = try? button.focus(.keyboard)
        keepOneStop()
        return true
    }
}
