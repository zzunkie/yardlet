import Foundation
import UWP
import WinUI

@MainActor
final class RailPullRequestGroup {
    struct Held {
        let url: URL
        let place: RailPullRequestParts.Place
    }

    private let redraw: @MainActor () -> Void
    private var parts: [URL: RailPullRequestParts] = [:]
    private var order: [URL] = []

    init(redraw: @escaping @MainActor () -> Void) {
        self.redraw = redraw
    }

    func parts(of url: URL) -> RailPullRequestParts {
        if !order.contains(url) { order.append(url) }
        if let known = parts[url] { return known }
        let made = RailPullRequestParts()
        made.redraw = redraw
        parts[url] = made
        return made
    }

    func forget() {
        parts = [:]
        order = []
    }

    func leave() -> Held? {
        order = []
        var held: Held?
        for (url, part) in parts {
            if let place = part.leave() { held = Held(url: url, place: place) }
        }
        return held
    }

    func restore(_ held: Held?) {
        parts = parts.filter { order.contains($0.key) }
        for (url, part) in parts where url != held?.url { part.restore(nil) }
        guard let held, parts[held.url]?.restore(held.place) != true, let first = order.first else { return }
        parts[first]?.restore(.link)
    }

    func showLoading(_ changes: SessionRailContent.Changes?, glyph: String) {
        guard let changes else { return }
        if let url = changes.pullRequest?.url { parts[url]?.showLoading(changes.pullRequestState, glyph: glyph) }
        for other in changes.otherPullRequests { parts[other.pullRequest.url]?.showLoading(other.state, glyph: glyph) }
    }
}

@MainActor
final class RailPullRequestParts {
    enum Place: Hashable {
        case link, refresh, autoMerge, check(String), passing, fix, rerun, merge, autoFix, notNow

        var heirs: [Place] { self == .notNow ? [self, .autoFix, .link] : [self, .link] }
    }

    private struct Log {
        let text: String
        let view: Border
        let scroller: ScrollViewer
        var host: StackPanel?
        var offset: Double = 0
    }

    var redraw: @MainActor () -> Void = {}
    private(set) var showsPassing = false
    private var pill: PullRequestPill?
    private var places: [Place: WinUI.Control] = [:]
    private var logs: [String: Log] = [:]
    private var placedLogs: Set<String> = []
    private var showsLoading = false

    static func drawn(_ changes: SessionRailContent.Changes?) -> SessionRailContent.Changes? {
        guard var changes else { return nil }
        let state = changes.pullRequestState, others = changes.otherPullRequests
        changes.pullRequestState = drawn(state)
        changes.otherPullRequests = others.map { other in
            var next = other
            next.state = drawn(other.state)
            return next
        }
        return changes
    }

    private static func drawn(_ state: PullRequestDetailCenter.TaskState?) -> PullRequestDetailCenter.TaskState? {
        var state = state
        if state?.detail != nil || state?.problem != nil { state?.isLoading = false }
        state?.lastAsked = nil
        state?.pendingMerge = nil
        state?.pendingHead = nil
        return state
    }

    func showPassing(_ shows: Bool) {
        showsPassing = shows
        redraw()
    }

    func leave() -> Place? {
        logs = logs.mapValues { log in
            var log = log
            log.offset = log.scroller.verticalOffset
            return log
        }
        placedLogs = []
        let held = places.first { $0.value.focusState != .unfocused }?.key
        places = [:]
        return held
    }

    @discardableResult
    func restore(_ held: Place?) -> Bool {
        logs = logs.filter { placedLogs.contains($0.key) }
        for log in logs.values where log.offset > 0 {
            try? log.scroller.updateLayout()
            _ = try? log.scroller.changeView(nil, log.offset, nil, true)
            try? log.scroller.updateLayout()
        }
        guard let held else { return false }
        for place in held.heirs {
            guard let control = places[place], control.isEnabled else { continue }
            try? control.updateLayout()
            if WindowKeyboard.give(to: control) { return true }
        }
        return false
    }

    func keep<Kept: WinUI.Control>(_ control: Kept, at place: Place) -> Kept {
        places[place] = control
        return control
    }

    func link(_ badge: TaskPullRequestBadge, open: @escaping @MainActor (URL) -> Void) -> Button {
        let pill = PullRequestPill(open: open)
        pill.show(badge)
        self.pill = pill
        return keep(pill.view, at: .link)
    }

    func refresh(_ glyph: String, action: @escaping @MainActor () -> Void) -> Button {
        showsLoading = false
        return keep(RailCards.iconButton(glyph, name: L10n.string("Refresh"), action: action), at: .refresh)
    }

    func showLoading(_ state: PullRequestDetailCenter.TaskState?, glyph: String) {
        let isLoading = state?.isLoading == true && (state?.detail != nil || state?.problem != nil)
        guard isLoading != showsLoading, let button = places[.refresh] as? Button else { return }
        showsLoading = isLoading
        button.content = isLoading ? Self.ring() : ComposerParts.glyph(glyph, size: 11, color: WindowsTheme.secondaryText)
    }

    func placeLog(_ text: String, of check: String, in list: StackPanel, make: () -> (view: Border, scroller: ScrollViewer)) {
        var log: Log
        if let known = logs[check], known.text == text {
            log = known
        } else {
            let made = make()
            log = Log(text: text, view: made.view, scroller: made.scroller)
        }
        log.host = ConversationCardPlacement.place(log.view, in: list, from: log.host)
        logs[check] = log
        placedLogs.insert(check)
    }

    static func ring() -> ProgressRing {
        let ring = ProgressRing()
        ring.width = 14
        ring.height = 14
        ring.horizontalAlignment = .left
        return ring
    }
}
