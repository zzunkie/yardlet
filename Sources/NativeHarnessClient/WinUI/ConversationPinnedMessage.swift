import Foundation
import UWP
import WinUI

@MainActor
final class ConversationPinnedMessage {
    private typealias Metrics = DesignPinnedMessageMetrics

    let view = Grid()
    var onPress: @MainActor (ConversationMark) -> Void = { _ in }
    var onLoseKeyboard: @MainActor () -> Void = {}
    private let button = Button()
    private let words = ComposerParts.label("", size: Double(DesignTypeMetrics.control), color: WindowsTheme.text, weight: 400)
    private let panel: DesignPanel
    private let ground = Border()
    private let fade = EdgeFade.line(.top, length: Double(Metrics.fade), on: .canvas)
    private var mark: ConversationMark?
    private static let scrollBar: Double = 14

    static func height(_ scale: WindowsTextScale) -> Double {
        scale.height(Double(Metrics.height), holding: Double(DesignTypeMetrics.control), around: 8)
    }

    static func clearance(_ scale: WindowsTextScale) -> Double { Double(Metrics.above) + height(scale) + 12 }

    static var clearance: Double { clearance(TextScale.shared.value) }

    init() {
        let line = Grid()
        line.columnSpacing = 8
        SidebarStyle.columns(line, [SidebarStyle.star, SidebarStyle.auto])
        words.textReadingOrder = .detectFromContent
        line.children.append(words)
        let arrow = ComposerParts.glyph(ComposerParts.Glyph.arrowUp, size: 10.5)
        try? Grid.setColumn(arrow, 1)
        line.children.append(arrow)
        ComposerParts.styleFlat(button)
        DesignParts.ring(around: button)
        DesignParts.keepRound(button, height: Double(Metrics.height))
        button.padding = Thickness(left: 13, top: 0, right: 11, bottom: 0)
        button.content = line
        button.allowFocusOnInteraction = false
        panel = DesignPanel(.control, button)
        panel.view.maxWidth = Double(Metrics.maximumWidth)
        panel.view.horizontalAlignment = .right
        panel.view.verticalAlignment = .top
        let column = Grid()
        WindowsTheme.conversationColumn(column, top: Double(Metrics.above))
        column.children.append(panel.view)
        ground.background = WindowsTheme.canvasShade.brush
        ground.verticalAlignment = .top
        ground.isHitTestVisible = false
        fade.visibility = .visible
        for part in [ground, fade] {
            part.maxWidth = WindowsTheme.contentWidth - 2 * Self.scrollBar
            view.children.append(part)
        }
        view.children.append(column)
        view.verticalAlignment = .top
        view.visibility = .collapsed
        fit()
        TextScale.shared.follow(self) { [weak self] in self?.fit() }
        button.click.addHandler { [weak self] _, _ in
            guard let self, let mark = self.mark else { return }
            self.onPress(mark)
        }
    }

    private func fit() {
        let height = Self.height(TextScale.shared.value), side = Self.scrollBar
        let whole = Double(Metrics.above) + height + Double(Metrics.fade), solid = (whole * 0.7).rounded()
        button.minHeight = height - 2 * DesignPanel.Kind.control.border
        ground.height = solid
        ground.margin = Thickness(left: side, top: 0, right: side, bottom: 0)
        fade.height = whole - solid
        fade.margin = Thickness(left: side, top: solid, right: side, bottom: 0)
    }

    func show(_ next: ConversationMark?) {
        guard next != mark else { return }
        let hadKeyboard = next == nil && button.focusState != .unfocused
        mark = next
        if let next {
            let title = next.title
            words.text = title
            try? AutomationProperties.setName(button, title)
            HoverHint.show(L10n.string("Go to this message"), on: button)
        }
        if hadKeyboard { onLoseKeyboard() }
        view.visibility = next == nil ? .collapsed : .visible
    }
}
