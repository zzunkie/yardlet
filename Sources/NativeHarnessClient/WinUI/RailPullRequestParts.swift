import Foundation
import UWP
import WinUI

@MainActor
final class RailPullRequestParts {
    enum Place: Hashable {
        case link, refresh, autoMerge, check(String), passing, fix, rerun, merge, autoFix
    }

    private struct Log {
        let text: String
        let view: Border
        let scroller: ScrollViewer
        var host: StackPanel?
        var offset: Double = 0
    }

    private var pill: PullRequestPill?
    private var places: [Place: WinUI.Control] = [:]
    private var logs: [String: Log] = [:]
    private var placedLogs: Set<String> = []
    private var showsLoading = false

    static func drawn(_ changes: SessionRailContent.Changes?) -> SessionRailContent.Changes? {
        var changes = changes
        if changes?.detail != nil { changes?.pullRequestState?.isLoading = false }
        changes?.pullRequestState?.lastAsked = nil
        changes?.pullRequestState?.pendingMerge = nil
        return changes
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

    func restore(_ held: Place?) {
        logs = logs.filter { placedLogs.contains($0.key) }
        for log in logs.values where log.offset > 0 {
            try? log.scroller.updateLayout()
            _ = try? log.scroller.changeView(nil, log.offset, nil, true)
        }
        guard let held else { return }
        for place in [held, .link] {
            guard let control = places[place], control.isEnabled else { continue }
            try? control.updateLayout()
            if (try? control.focus(.programmatic)) == true { return }
        }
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

    func showLoading(_ changes: SessionRailContent.Changes?, glyph: String) {
        let isLoading = changes?.pullRequestState?.isLoading == true && changes?.detail != nil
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
