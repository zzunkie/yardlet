import Foundation
import Observation
import UWP
import WinUI

@MainActor
enum PullRequestTones {
    static func colors(_ tone: TaskPullRequestBadge.Tone) -> (text: ThemeColor, fill: ThemeColor) {
        switch tone {
        case .neutral: (text: WindowsTheme.secondaryText, fill: WindowsTheme.subtleFill)
        case .success: (text: SidebarStyle.green, fill: greenFill)
        case .pending: (text: SidebarStyle.orange, fill: orangeFill)
        case .failure: (text: SidebarStyle.red, fill: redFill)
        case .merged: (text: purple, fill: purpleFill)
        }
    }

    static func glyph(_ glyph: TaskPullRequestBadge.Glyph) -> String {
        switch glyph {
        case .pullRequest: RailCards.Glyph.pullRequest
        case .merged: "\u{E8EB}"
        case .approved: "\u{E930}"
        case .changesRequested: "\u{EA39}"
        case .checksFailing: "\u{E7BA}"
        }
    }

    private static let purple = ThemeColor(light: .rgb(0.69, 0.32, 0.87), dark: .rgb(0.75, 0.35, 0.95))
    private static let greenFill = ThemeColor(light: .tint(0.20, 0.78, 0.35), dark: .tint(0.19, 0.82, 0.35))
    private static let orangeFill = ThemeColor(light: .tint(1.00, 0.58, 0.00), dark: .tint(1.00, 0.62, 0.04))
    private static let redFill = ThemeColor(light: .tint(1.00, 0.23, 0.19), dark: .tint(1.00, 0.27, 0.23))
    private static let purpleFill = ThemeColor(light: .tint(0.69, 0.32, 0.87), dark: .tint(0.75, 0.35, 0.95))
}

private extension UWP.Color {
    static func tint(_ red: Double, _ green: Double, _ blue: Double) -> UWP.Color {
        func byte(_ value: Double) -> UInt8 { UInt8((min(max(value, 0), 1) * 255).rounded()) }
        return UWP.Color(a: byte(0.12), r: byte(red), g: byte(green), b: byte(blue))
    }
}

@MainActor
final class PullRequestPill {
    let view = Button()
    private let pill = Border()
    private let mark = ComposerParts.glyph("", size: 11)
    private let number = ComposerParts.label("", size: 12)
    private let checks = Ellipse()
    private var badge: TaskPullRequestBadge?
    private static let height: Double = 20

    init(open: @escaping @MainActor (URL) -> Void) {
        let words = StackPanel()
        words.orientation = .horizontal
        words.spacing = 4
        words.verticalAlignment = .center
        words.children.append(mark)
        words.children.append(number)
        checks.width = SidebarStyle.statusDotSize
        checks.height = SidebarStyle.statusDotSize
        checks.verticalAlignment = .center
        words.children.append(checks)
        pill.child = words
        SidebarStyle.least(Self.height, of: pill)
        pill.cornerRadius = ConversationStyle.corners(Self.height / 2)
        pill.padding = Thickness(left: 7, top: 0, right: 7, bottom: 0)
        view.content = pill
        view.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        ComposerParts.styleFlat(view, radius: Self.height / 2)
        view.verticalAlignment = .center
        view.click.addHandler { [weak self] _, _ in
            if let url = self?.badge?.url { open(url) }
        }
    }

    func show(_ next: TaskPullRequestBadge) {
        guard next != badge else { return }
        badge = next
        let colors = PullRequestTones.colors(next.tone)
        pill.background = colors.fill.brush
        mark.glyph = PullRequestTones.glyph(next.glyph)
        mark.foreground = colors.text.brush
        number.text = next.title
        number.foreground = colors.text.brush
        checks.visibility = next.checksTone == nil ? .collapsed : .visible
        if let tone = next.checksTone { checks.fill = PullRequestTones.colors(tone).text.brush }
        try? AutomationProperties.setName(view, next.accessibilityLabel)
        try? AutomationProperties.setItemStatus(view, next.accessibilityValue)
        try? ToolTipService.setToolTip(view, next.help)
    }
}

@MainActor
final class HeaderPullRequest {
    var view: Button { pill.view }
    private let pill = PullRequestPill { _ = WindowsBrowser.openLink($0) }
    private let read: @MainActor (UUID) -> TaskPullRequest?
    private var task: UUID?
    private var reads = 0

    init(read: @escaping @MainActor (UUID) -> TaskPullRequest?) {
        self.read = read
        view.visibility = .collapsed
    }

    var interactive: [FrameworkElement] { view.visibility == .visible ? [view] : [] }

    func show(_ next: UUID?, again: Bool = false) {
        guard next != task || again else { return }
        task = next
        follow()
    }

    private func follow() {
        reads += 1
        let current = reads
        guard let task else {
            draw(nil)
            return
        }
        let found = withObservationTracking {
            read(task)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.reads == current else { return }
                self.follow()
            }
        }
        draw(found.map(TaskPullRequestBadge.init))
    }

    private func draw(_ next: TaskPullRequestBadge?) {
        if let next { pill.show(next) }
        let shown: Visibility = next == nil ? .collapsed : .visible
        if view.visibility != shown { view.visibility = shown }
    }
}
