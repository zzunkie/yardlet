import Foundation
import Observation
import UWP
import WinUI

@MainActor
final class MailNotices {
    private static let side: Double = 16
    private static let below: Double = 24

    let view = StackPanel()
    var rest: @MainActor () -> Void = {}
    private let center: MailboxCenter
    private let window: MailWindowState
    private let log: QAEventLog
    private let failure: MailToast
    private let undo: MailToast
    private var drawn = WindowsMailNoticeWords()
    private var generation = 0

    init(center: MailboxCenter, window: MailWindowState, log: QAEventLog) {
        self.center = center
        self.window = window
        self.log = log
        failure = MailToast(L10n.string("Close")) { window.closeFailureNotice() }
        undo = MailToast(L10n.string("Undo"), key: "Ctrl+Z") { window.undo(in: center) }
        view.spacing = 8
        view.verticalAlignment = .bottom
        view.horizontalAlignment = .center
        view.margin = Self.margin(isAboveReply: false)
        for toast in [failure, undo] { view.children.append(toast.view) }
    }

    func start() { follow() }

    func stop() {
        generation += 1
    }

    private static func margin(isAboveReply: Bool) -> Thickness {
        DesignParts.sides(side, 0, nil, isAboveReply ? Double(DesignMailMetrics.toastAboveReply) : below)
    }

    private func follow() {
        generation += 1
        let current = generation
        let words = withObservationTracking {
            WindowsMailNoticeWords.of(window, in: center)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.follow()
            }
        }
        show(words)
    }

    private func show(_ next: WindowsMailNoticeWords) {
        guard next != drawn else { return }
        let before = drawn
        drawn = next
        view.margin = Self.margin(isAboveReply: next.isAboveReply)
        let leaves = (next.failure == nil && failure.hasKeyboard) || (next.undo == nil && undo.hasKeyboard)
        if leaves { rest() }
        failure.show(next.failure, isNew: next.failure != before.failure)
        undo.show(next.undo?.words, isNew: next.undo?.id != before.undo?.id)
        if next.failure != before.failure { log.write("mail notice: failure \(next.failure == nil ? "gone" : "shown")") }
        if next.undo?.id != before.undo?.id { log.write("mail notice: undo \(next.undo == nil ? "gone" : "shown")") }
    }
}

@MainActor
private final class MailToast {
    private static let paper = Tint(light: .gray(1), dark: .gray(0.1), design: \.page)

    let view = Border()
    private let words = TextBlock()
    private let button = Button()

    init(_ action: String, key: String? = nil, perform: @escaping @MainActor () -> Void) {
        let height = Double(DesignMailMetrics.toast), size = Double(DesignTypeMetrics.control), paper = Self.paper
        words.fontSize = size
        words.foreground = paper.solid.brush
        words.textWrapping = .wrap
        words.textTrimming = .characterEllipsis
        words.maxLines = 2
        words.verticalAlignment = .center
        ComposerParts.styleFlat(button, pointerOver: paper.opacity(0.16).brush, pressed: paper.opacity(0.1).brush,
                                radius: Double(DesignRadiusMetrics.row))
        button.content = ComposerParts.label(action, size: size, color: paper.solid, weight: 600)
        button.padding = DesignParts.sides(8, 4)
        button.minHeight = 0
        button.verticalAlignment = .center
        button.focusVisualPrimaryBrush = paper.solid.brush
        button.focusVisualSecondaryThickness = DesignParts.even(0)
        try? AutomationProperties.setName(button, action)
        if let key { try? AutomationProperties.setAcceleratorKey(button, key) }
        button.click.addHandler { _, _ in PressOnce.act { perform() } }
        let row = Grid()
        row.columnSpacing = 6
        SidebarStyle.columns(row, [SidebarStyle.star, SidebarStyle.auto])
        row.children.append(words)
        try? Grid.setColumn(button, 1)
        row.children.append(button)
        view.child = row
        view.background = WindowsTheme.text.brush
        view.minHeight = height
        view.cornerRadius = ConversationStyle.corners(height / 2)
        view.padding = DesignParts.sides(18, 6, 10)
        view.horizontalAlignment = .center
        view.visibility = .collapsed
    }

    var hasKeyboard: Bool { button.focusState != .unfocused }

    func show(_ text: String?, isNew: Bool) {
        ConnectorSetupParts.show(view, when: text != nil)
        guard let text, isNew else { return }
        WholeWords.show(text, in: words)
        if ScreenReader.isInFront(view) { ScreenReader.say(text, from: words) }
    }
}
