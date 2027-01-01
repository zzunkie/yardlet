#if DEBUG
import Foundation
import UWP
import WinUI

@MainActor
final class DesignSheet {
    nonisolated static let isAsked = ProcessInfo.processInfo.environment["YARDLET_DESIGN_SHEET"] == "1"

    let view = ScrollViewer()
    private static let columns = ["", "Rest", "Hovered", "Pressed", "Focused", "Disabled", "Busy"]
    private let page = StackPanel()
    private var kept: [AnyObject] = []
    private var isTold = false

    init() {
        page.spacing = 14
        page.padding = DesignParts.even(24)
        view.content = page
        view.background = WindowsTheme.canvasShade.brush
        view.horizontalScrollBarVisibility = .auto
        row(Self.columns.map { Self.note($0) })
        buttons()
        tools()
        choices()
        fields()
        grounds()
        progress()
        settings()
        view.loaded.addHandler { [weak self] _, _ in self?.tell() }
    }

    private func tell() {
        guard !isTold else { return }
        isTold = true
        QAEventLog.shared.write("design sheet: shown")
    }

    private func row(_ cells: [FrameworkElement?]) {
        let row = Grid()
        SidebarStyle.columns(row, [SidebarStyle.pixels(150)] + cells.dropFirst().map { _ in SidebarStyle.pixels(170) })
        for (index, cell) in cells.enumerated() {
            guard let cell else { continue }
            cell.horizontalAlignment = .left
            cell.verticalAlignment = .center
            try? Grid.setColumn(cell, Int32(index))
            row.children.append(cell)
        }
        page.children.append(row)
    }

    private static func note(_ words: String) -> TextBlock {
        let block = DesignParts.words(words, size: DesignParts.captionSize, weight: 400)
        block.foreground = WindowsTheme.secondaryText.brush
        return block
    }

    private static func drawn(_ content: FrameworkElement, _ part: WindowsDesignPart, _ state: WindowsDesignPart.State,
                              width: Double? = nil, height: Double, side: Double = 0, radius: Double? = nil) -> Border {
        let face = Border()
        face.background = DesignPartColors.fill(part, state).brush
        face.borderBrush = DesignPartColors.outline.brush
        face.borderThickness = DesignParts.even(1)
        face.backgroundSizing = .outerBorderEdge
        face.cornerRadius = ConversationStyle.corners(radius ?? height / 2)
        face.minHeight = height
        if let width { face.minWidth = width }
        face.padding = DesignParts.sides(max(0, side - 1))
        content.horizontalAlignment = .center
        face.child = content
        return face
    }

    private static func focused(_ element: FrameworkElement, radius: Double) -> Grid {
        let outset = Double(DesignFocusRingMetrics.outset), both = Grid(), ring = Border()
        ring.margin = DesignParts.even(-outset)
        ring.borderBrush = WindowsTheme.focus.brush
        ring.borderThickness = DesignParts.even(Double(DesignFocusRingMetrics.width))
        ring.cornerRadius = ConversationStyle.corners(radius + outset)
        ring.isHitTestVisible = false
        both.children.append(element)
        both.children.append(ring)
        return both
    }

    private static func disabled<Part: WinUI.Control>(_ control: Part) -> Part {
        control.isEnabled = false
        return control
    }

    private func buttons() {
        let parts: [(WindowsDesignPart, String)] = [(.primary, "Primary"), (.plain, "Plain"), (.quiet, "Quiet"),
                                                    (.destructive, "Destructive"), (.quietDestructive, "Quiet destructive")]
        for (part, name) in parts {
            for size in WindowsDesignButtonSize.allCases where size == .regular || part == .primary || part == .plain {
                buttonRow(part, name, size)
            }
        }
        row([Self.note("Sign and key")] + [DesignParts.button("Send", as: .primary, sign: "\u{E724}", key: "Ctrl+Enter") {}])
    }

    private func buttonRow(_ part: WindowsDesignPart, _ name: String, _ size: WindowsDesignButtonSize) {
        func drawn(_ state: WindowsDesignPart.State) -> Border {
            let face = DesignParts.face(name, as: part, sign: nil, key: nil)
            face.title.foreground = DesignPartColors.words(part, state).brush
            return Self.drawn(face.view, part, state, height: size.height, side: size.side)
        }
        let busy = DesignWaitingButton(name, as: part, size: size) {}
        busy.isWaiting = true
        kept.append(busy)
        row([Self.note("\(name) \(Int(size.height))"), DesignParts.button(name, as: part, size: size) {}, drawn(.hovered),
             drawn(.pressed), Self.focused(DesignParts.button(name, as: part, size: size) {}, radius: size.height / 2),
             Self.disabled(DesignParts.button(name, as: part, size: size) {}), busy.view])
    }

    private func tools() {
        for (isProminent, name) in [(false, "Icon button"), (true, "Prominent icon")] {
            let part: WindowsDesignPart = isProminent ? .primary : .quiet, side = WindowsDesignTool.round.width
            func make() -> Button { DesignParts.iconButton("\u{E710}", name: name, isProminent: isProminent) {} }
            func drawn(_ state: WindowsDesignPart.State) -> Border {
                let sign = DesignParts.sign("\u{E710}", size: WindowsDesignTool.round.glyph)
                sign.foreground = DesignPartColors.words(part, state).brush
                return Self.drawn(sign, part, state, width: side, height: side)
            }
            row([Self.note(name), make(), drawn(.hovered), drawn(.pressed), Self.focused(make(), radius: side / 2),
                 Self.disabled(make())])
        }
        for (kind, name) in [(WindowsDesignTool.round, "Round tool"), (.alone, "Tool alone"), (.sidebar, "Sidebar tool")] {
            toolRow(kind, name)
        }
        let codes = ["\u{E756}", "\u{E774}", "\u{E8A7}"]
        let group = codes.map { tool(.grouped, $0, "Tool") }
        group[1].isOn = true
        let panel = DesignTool.group(group), alone = DesignTool.group([tool(.alone, "\u{E946}", "Info")])
        kept += [panel, alone]
        row([Self.note("Tool group, chosen"), panel.view, alone.view])
        let menu = MenuFlyout()
        for title in ["One", "Two"] { menu.items.append(ComposerParts.menuItem(title) {}) }
        let other = MenuFlyout()
        for title in ["One", "Two"] { other.items.append(ComposerParts.menuItem(title) {}) }
        let split = DesignParts.splitButton("Split", menuName: "More", menu: menu) {}
        let primary = DesignParts.splitButton("Split", isPrimary: true, menuName: "More", menu: other) {}
        row([Self.note("Split button"), split, primary, nil, nil,
             Self.disabled(DesignParts.splitButton("Split", menuName: "More", menu: MenuFlyout()) {})])
    }

    private func tool(_ kind: WindowsDesignTool, _ code: String, _ name: String) -> DesignTool {
        let tool = DesignTool(kind, code, name: name) {}
        kept.append(tool)
        return tool
    }

    private func toolRow(_ kind: WindowsDesignTool, _ name: String) {
        func drawn(_ state: WindowsDesignPart.State) -> Border {
            let sign = DesignParts.sign("\u{E8A7}", size: kind.glyph)
            sign.foreground = DesignPartColors.words(kind.part, state).brush
            return Self.drawn(sign, kind.part, state, width: kind.width, height: kind.height,
                              radius: kind.radius(height: kind.height))
        }
        let off = tool(kind, "\u{E8A7}", name), focused = tool(kind, "\u{E8A7}", name), dim = tool(kind, "\u{E8A7}", name)
        let on = tool(kind, "\u{E8A7}", name)
        on.isOn = true
        dim.button.isEnabled = false
        row([Self.note("\(name), last chosen"), off.view, drawn(.hovered), drawn(.pressed),
             Self.focused(focused.view, radius: kind.radius(height: kind.height)), dim.view, on.view])
    }

    private func choices() {
        let options = ["Light", "Dark", "System"].map { (value: $0, title: $0) }
        func switcher() -> DesignSwitcher {
            let made = DesignSwitcher(named: "Theme", options: options, selected: "Light") { _ in }
            kept.append(made)
            return made
        }
        let wide = switcher(), dim = switcher(), narrow = switcher()
        dim.isEnabled = false
        wide.view.margin = DesignParts.sides(0, 0, -160, 0)
        dim.view.margin = DesignParts.sides(0, 0, -160, 0)
        row([Self.note("Segments"), wide.view, nil, nil, nil, dim.view])
        let place = Grid()
        place.width = 120
        place.children.append(narrow.view)
        narrow.follow(place)
        row([Self.note("Segments, no room"), place])
        for isOn in [false, true] {
            let box = DesignChoiceParts.checkBox("Check", isOn: isOn), radio = DesignChoiceParts.radio("Radio", in: "a", isOn: isOn)
            let dim = DesignChoiceParts.radio("Radio", in: "b\(isOn)", isOn: isOn)
            row([Self.note(isOn ? "Chosen" : "Not chosen"), box, radio, DesignChoiceParts.radioMark(isOn: isOn), nil,
                 Self.disabled(DesignChoiceParts.checkBox("Check", isOn: isOn)), Self.disabled(dim)])
        }
    }

    private func fields() {
        for (kind, name) in [(DesignEntry.Kind.standard, "Field"), (.search, "Search"), (.secure, "Secret")] {
            func field() -> DesignEntry {
                let made = DesignEntry(name, kind: kind, hint: "Hint", key: kind == .search ? "Ctrl+K" : nil)
                made.view.width = 156
                kept.append(made)
                return made
            }
            let hovered = field(), focused = field(), refused = field(), dim = field(), filled = field()
            hovered.draw(.hovered)
            focused.draw(.focused)
            refused.refuse("Not accepted")
            dim.isEnabled = false
            filled.text = "Words"
            row([Self.note("\(name), then filled, refused"), field().view, hovered.view, filled.view, focused.view, dim.view,
                 refused.view])
        }
    }

    private func grounds() {
        func panel(_ kind: DesignPanel.Kind, _ name: String) -> FrameworkElement {
            let words = DesignParts.words(name, weight: 400)
            words.foreground = WindowsTheme.text.brush
            let panel = DesignPanel(kind, words)
            panel.padding = DesignParts.even(14)
            kept.append(panel)
            return panel.view
        }
        row([Self.note("Grounds"), panel(.plate, "Plate"), panel(.lifted, "Lifted"), panel(.control, "Control"),
             panel(.surface, "Surface"), panel(.floatingPlate, "Floating")])
        let card = DesignFloatingPanel()
        for index in 1...3 {
            let words = DesignParts.words("Line \(index)", weight: 400)
            words.foreground = WindowsTheme.text.brush
            words.minHeight = Double(DesignMetrics.infoLine)
            card.content.children.append(words)
        }
        kept.append(card)
        row([Self.note("Floating card"), card.view])
        (card.view.parent as? Grid)?.columnDefinitions.getAt(1)?.width = SidebarStyle.auto
    }

    private func progress() {
        let meter = DesignProgressParts.meter(0.45, name: "Used"), full = DesignProgressParts.meter(0.9, name: "Used", warns: true)
        for part in [meter, full] { part.width = 140 }
        row([Self.note("Meter"), meter, full, DesignProgressParts.meter(0, name: "Used")])
        row([Self.note("Ring, spinner"), DesignProgressParts.ring(0.45, name: "Used"), DesignProgressParts.ring(0.9, name: "Used"),
             DesignProgressParts.spinner(), DesignProgressParts.spinner(isLarge: true)])
    }

    private func settings() {
        let on = SettingsGroup.toggle(named: "Switch")
        on.isOn = true
        let group = DesignSettingRows.group("Group", note: "A note below the group.", rows: [
            DesignSettingRows.row("Title", detail: "A second line that explains it.", control: on),
            DesignSettingRows.row("Title", control: DesignParts.button("Change", size: .small) {})
        ])
        group.maxWidth = 620
        group.horizontalAlignment = .left
        group.width = 620
        page.children.append(group)
    }
}
#endif
