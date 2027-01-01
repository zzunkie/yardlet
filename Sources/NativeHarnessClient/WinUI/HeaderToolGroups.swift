import Foundation
import UWP
import WinUI

@MainActor
final class HeaderToolGroups {
    typealias Kind = HeaderPanelButtons.Kind

    nonisolated static let order: [Kind] = [.find, .terminal, .sidePanel, .rail]

    let more = DesignTool(.alone, "\u{E712}", name: L10n.string("More")) {}
    private let tools: [(kind: Kind, tool: DesignTool)]
    private let group: DesignPanel
    private let info: DesignPanel
    private let rest: DesignPanel

    init() {
        let look = TitleBarLook.shown
        tools = Self.order.map { kind in
            let isRail = kind == .rail
            return (kind: kind, tool: DesignTool(isRail ? .alone : .grouped, look.panelGlyph(kind.glyph, isRail: isRail),
                                                 name: kind.name(isOn: false)) {})
        }
        group = DesignTool.group(tools.filter { $0.kind != .rail }.map(\.tool))
        info = DesignTool.group(tools.filter { $0.kind == .rail }.map(\.tool))
        rest = DesignTool.group([more])
        for part in groups { part.visibility = .collapsed }
    }

    var buttons: [(kind: Kind, button: Button)] { tools.map { (kind: $0.kind, button: $0.tool.button) } }

    var groups: [FrameworkElement] { [group.view, info.view, rest.view] }

    func show(_ kind: Kind, isOn: Bool) {
        tools.first { $0.kind == kind }?.tool.isOn = isOn
    }

    func place(_ offered: Set<Kind>, isFolded: Bool, or fallback: WinUI.Control?) {
        let shown = isFolded ? [] : offered
        let next = isFolded ? more.button : fallback
        if isFolded { rest.view.visibility = .visible }
        for (kind, tool) in tools { KeptKeyboard.show(tool.view, when: shown.contains(kind), or: next) }
        KeptKeyboard.show(group.view, when: shown.contains { $0 != .rail }, or: next)
        KeptKeyboard.show(info.view, when: shown.contains(.rail), or: next)
        KeptKeyboard.show(rest.view, when: isFolded, or: fallback)
    }
}
