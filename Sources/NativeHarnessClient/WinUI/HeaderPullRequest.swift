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
        case .awaitingReview: RailPullRequest.Glyph.person
        case .checksFailing: "\u{E7BA}"
        }
    }

    private static let purple = ThemeColor(light: .rgb(0.69, 0.32, 0.87), dark: .rgb(0.75, 0.35, 0.95), design: \.keyword)
    private static let greenFill = ThemeColor(light: .tint(0.20, 0.78, 0.35), dark: .tint(0.19, 0.82, 0.35),
                                               design: { DesignColor($0.ok.rgb, WindowsDesignSkin.strongestTint) })
    private static let orangeFill = ThemeColor(light: .tint(1.00, 0.58, 0.00), dark: .tint(1.00, 0.62, 0.04),
                                                design: { DesignColor($0.warn.rgb, WindowsDesignSkin.strongestTint) })
    private static let redFill = ThemeColor(light: .tint(1.00, 0.23, 0.19), dark: .tint(1.00, 0.27, 0.23),
                                             design: { DesignColor($0.bad.rgb, WindowsDesignSkin.strongestTint) })
    private static let purpleFill = ThemeColor(light: .tint(0.69, 0.32, 0.87), dark: .tint(0.75, 0.35, 0.95),
                                                design: { DesignColor($0.keyword.rgb, WindowsDesignSkin.strongestTint) })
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
    private let number = ConversationStyle.steady(ComposerParts.label("", size: 12))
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
    struct Found: Equatable {
        var current: TaskPullRequestBadge?
        var others: [TaskPullRequestBadge] = []

        init(_ current: TaskPullRequest? = nil, others: [TaskPullRequest] = []) {
            guard let current else { return }
            self.current = TaskPullRequestBadge(current)
            self.others = others.map(TaskPullRequestBadge.init)
        }
    }

    let view = StackPanel()
    var onCount: @MainActor () -> Void = {}
    var fallback: WinUI.Control?
    private let pill = PullRequestPill { _ = WindowsBrowser.openLink($0) }
    private let others = HeaderOtherPullRequests { _ = WindowsBrowser.openLink($0) }
    private let read: @MainActor (UUID) -> Found
    private var task: UUID?
    private var reads = 0

    init(read: @escaping @MainActor (UUID) -> Found) {
        self.read = read
        view.orientation = .horizontal
        view.spacing = 8
        view.verticalAlignment = .center
        view.visibility = .collapsed
        view.children.append(pill.view)
        for element in others.elements { view.children.append(element) }
        others.fallback = pill.view
    }

    var interactive: [FrameworkElement] { view.visibility == .visible ? [pill.view] + others.interactive : [] }
    var othersCount: Int { others.count }
    var isShown: Bool { view.visibility == .visible }

    func show(_ next: UUID?, again: Bool = false) {
        guard next != task || again else { return }
        task = next
        follow()
    }

    func fit(_ extent: HeaderServers.Extent) {
        others.fit(extent)
    }

    private func follow() {
        reads += 1
        let current = reads
        guard let task else {
            draw(Found())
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
        draw(found)
    }

    private func draw(_ next: Found) {
        if let current = next.current { pill.show(current) }
        let shown: Visibility = next.current == nil ? .collapsed : .visible
        let before = (view.visibility, others.count)
        KeptKeyboard.show(view, when: next.current != nil, or: fallback)
        others.show(next.others)
        if before != (shown, others.count) { onCount() }
    }
}

@MainActor
final class HeaderOtherPullRequests {
    nonisolated static let badgeLimit = 2
    nonisolated static let countWidth: Double = 46
    private nonisolated static let subjectLimit = 48
    private let badges: [PullRequestPill]
    private let more = DropDownButton()
    private let moreText = ComposerParts.label("", size: 12, weight: 400)
    private let open: @MainActor (URL) -> Void
    private var pullRequests: [TaskPullRequestBadge] = []
    private var listed: [TaskPullRequestBadge] = []
    private var extent = HeaderServers.Extent.none
    var fallback: WinUI.Control?

    init(open: @escaping @MainActor (URL) -> Void) {
        self.open = open
        badges = (0..<Self.badgeLimit).map { _ in PullRequestPill(open: open) }
        more.content = moreText
        SidebarStyle.stylePlain(more)
        more.padding = Thickness(left: 4, top: 3, right: 4, bottom: 3)
        more.cornerRadius = ConversationStyle.corners(6)
        more.verticalAlignment = .center
        try? AutomationProperties.setName(more, L10n.string("This task's other pull requests"))
        for element in elements { element.visibility = .collapsed }
    }

    var elements: [FrameworkElement] { badges.map(\.view) + [more] }
    var interactive: [FrameworkElement] { elements.filter { $0.visibility == .visible } }
    var count: Int { pullRequests.count }

    func show(_ next: [TaskPullRequestBadge]) {
        guard next != pullRequests else { return }
        pullRequests = next
        place()
    }

    func fit(_ next: HeaderServers.Extent) {
        guard next != extent else { return }
        extent = next
        place()
    }

    nonisolated static func badgeCount(of count: Int, in extent: HeaderServers.Extent) -> Int {
        extent == .all ? min(count, badgeLimit) : 0
    }

    nonisolated static func moreTitle(_ count: Int, in extent: HeaderServers.Extent) -> String {
        extent == .none ? "+\(count)" : L10n.format("and %lld more", count)
    }

    nonisolated static func line(_ badge: TaskPullRequestBadge) -> String {
        guard let subject = badge.subject, subject.count > subjectLimit else { return badge.menuTitle }
        let short = subject.prefix(subjectLimit).trimmingCharacters(in: .whitespaces) + "…"
        return ([badge.title, short] + badge.facts).joined(separator: " · ")
    }

    private func place() {
        let shown = Self.badgeCount(of: pullRequests.count, in: extent)
        for (index, pill) in badges.enumerated() {
            if index < shown { pill.show(pullRequests[index]) }
            KeptKeyboard.show(pill.view, when: index < shown, or: fallback)
        }
        let rest = Array(pullRequests.dropFirst(shown))
        if !rest.isEmpty {
            let title = Self.moreTitle(rest.count, in: extent)
            if moreText.text != title { moreText.text = title }
        }
        KeptKeyboard.show(more, when: !rest.isEmpty, or: fallback)
        list(rest)
    }

    private func list(_ rest: [TaskPullRequestBadge]) {
        guard rest != listed else { return }
        listed = rest
        guard !rest.isEmpty else { return }
        let menu = MenuFlyout()
        for badge in rest {
            let url = badge.url, open = open
            menu.items.append(ComposerParts.menuItem(Self.line(badge)) { open(url) })
        }
        more.flyout = menu
        try? ToolTipService.setToolTip(more, rest.map(\.menuTitle).joined(separator: "\n"))
    }
}
