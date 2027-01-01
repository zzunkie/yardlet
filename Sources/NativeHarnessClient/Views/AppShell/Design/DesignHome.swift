import AppKit
import SwiftUI

struct DesignHome<Bottom: View, Extra: View>: View {
    let activity: NewTaskHomeActivity
    let size: CGSize
    var replyTaskID: UUID?
    let onAction: (NewTaskHomeAction) -> Void
    @Binding var keyboard: NewTaskHomeListKeyboard
    var focus: FocusState<NewTaskHomeLists.Part?>.Binding
    let onListed: ([NewTaskHomeListKeyboard.Entry]) -> Void
    let onReturnToComposer: () -> Void
    @ViewBuilder let bottom: () -> Bottom
    @ViewBuilder let quietExtra: () -> Extra

    @Environment(TaskPullRequestMonitor.self) private var pullRequests: TaskPullRequestMonitor?
    @Environment(\.calendarCenter) private var calendarCenter
    @Environment(\.homeTitle) private var homeTitle
    @State private var calendarViewer = UUID()
    @State private var screenID = UUID()
    @State private var places: [DeskZone: [String]] = [:]
    @State private var showsAllNews = false
    @State private var openFamilies: Set<UUID> = []
    @State private var clock: Date?
    @State private var dateBottom: CGFloat = 0
    @AppStorage(NewTaskHomeView.runningOpenKey, store: .yardlet) private var showsRunning = false
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        let now = max(activity.now, clock ?? .distantPast)
        let desk = activity.desk { pullRequests?.pullRequest(for: $0) }.keeping(places)
        let news = HomeNewsRow.rows(finished: desk.finished, among: activity.sessions)
        let quiet = desk.waiting.isEmpty && desk.finished.isEmpty
        let today = DeskProjection.today(of: now)
        Group {
            if quiet { quietView(desk) } else { busyView(desk, news: news, now: now, today: today) }
        }
        .onChange(of: entries(desk, news: news), initial: true) { _, entries in onListed(entries) }
        .onChange(of: calendarOn ? today : nil, initial: true) { _, today in
            if let today { calendarCenter?.show(today, for: calendarViewer) } else { calendarCenter?.stopShowing(for: calendarViewer) }
        }
        .onChange(of: desk.listed, initial: true) { _, listed in places = Desk.places(places, listing: listed) }
        .onChange(of: quiet) { _, quiet in if quiet { title(nil) } }
        .onChange(of: HomeDay.start(of: now)) { if !quiet { homeTitle?.dayTurned(to: now) } }
        .task(id: pullRequestTargets) { pullRequests?.showHome(pullRequestTargets, screen: screenID) }
        .task(id: HomeDay.start(of: now)) {
            let wait = HomeDay.nextMidnight(after: Date()).timeIntervalSinceNow
            try? await Task.sleep(for: .seconds(max(1, wait)))
            if !Task.isCancelled { clock = Date() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in clock = Date() }
        .onDisappear {
            pullRequests?.showHome([], screen: screenID)
            calendarCenter?.stopShowing(for: calendarViewer)
            title(nil)
        }
    }

    private var calendarOn: Bool { calendarCenter?.isEnabled == true }

    private func busyView(_ desk: Desk, news: [HomeNewsRow], now: Date, today: DateInterval) -> some View {
        let next = calendarOn ? calendarCenter.flatMap { HomeDay.nextEvent(in: $0.events(in: today), now: now) } : nil
        return ScrollView {
            keyboardZones(desk, news: news) {
                VStack(alignment: .leading, spacing: ParitySpace.s8) {
                    DesignHomeHead(date: now, next: next, onOpenEvent: { onAction(.openEvent($0)) },
                                   onDateBottom: { if dateBottom != $0 { dateBottom = $0 } })
                        .padding(.bottom, 18)
                    if !desk.waiting.isEmpty { attention(desk) }
                    if !news.isEmpty { newsZone(desk, news: news) }
                    if !desk.families.isEmpty { running(desk).padding(.top, 6) }
                }
            }
            .frame(maxWidth: DesignMetrics.column)
            .padding(.horizontal, DesignHomeMetrics.side)
            .padding(.top, 20)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity)
            .coordinateSpace(.named(DesignHomeHead.scrollSpace))
        }
        .defaultScrollAnchor(.top)
        .overlay(alignment: .top) { ConversationTopEdgeFade() }
        .onScrollGeometryChange(for: Bool.self) { geometry in
            HomeDay.showsCompactDate(scrolledBy: geometry.contentOffset.y + geometry.contentInsets.top, dateBottom: dateBottom)
        } action: { _, shows in title(shows ? now : nil) }
        .safeAreaInset(edge: .bottom, spacing: 0) { bar }
    }

    private var bar: some View {
        VStack(spacing: 10) { bottom() }
            .frame(maxWidth: DesignMetrics.column + 28)
            .padding(.horizontal, 14)
            .padding(.top, ParitySpace.s8)
            .padding(.bottom, 14)
            .frame(maxWidth: .infinity)
            .background {
                VStack(spacing: 0) {
                    LinearGradient(colors: [ParityTheme.canvas.opacity(0), ParityTheme.canvas], startPoint: .top, endPoint: .bottom)
                        .frame(height: ParitySpace.s24)
                    ParityTheme.canvas
                }
                .allowsHitTesting(false)
            }
    }

    private func quietView(_ desk: Desk) -> some View {
        ScrollView {
            VStack(spacing: 22) {
                Spacer(minLength: ParitySpace.s24)
                Text(L10n.string("What would you like to do?"))
                    .font(.parity(.title, weight: .semibold, scale: interfaceScale))
                    .foregroundStyle(ParityTheme.text)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                VStack(spacing: 10) { bottom() }
                    .environment(\.composerOpensDown, true)
                    .zIndex(1)
                if !desk.families.isEmpty {
                    keyboardZones(desk, news: []) { running(desk) }
                        .frame(maxWidth: showsRunning ? .infinity : nil)
                }
                quietExtra()
                Spacer(minLength: ParitySpace.s24)
                Spacer(minLength: ParitySpace.s24)
            }
            .frame(maxWidth: DesignMetrics.column + 28, minHeight: size.height)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.top)
    }

    private func attention(_ desk: Desk) -> some View {
        VStack(spacing: ParitySpace.s8) {
            ForEach(desk.waiting) { item in
                let request: NewTaskHomeRequestLine? = if case .request = item.kind { activity.requestLine(item.session) } else { nil }
                let approves = if case .request = item.kind { activity.approves(item.session) } else { false }
                DesignHomeCard(
                    item: item, request: request, detail: item.detail(asking: request, answerLine: activity.answerLine),
                    approves: approves, isHighlighted: isHighlighted(.row(.desk(.waiting), item.id.uuidString)),
                    isAnswering: replyTaskID == item.id,
                    onAnswer: { onAction(replyTaskID == item.id ? .openTask(item.id) : .reply(item.id)) },
                    onOpen: { onAction(.openTask(item.id)) },
                    onApprove: { activity.onApprove(item.session, $0) },
                    onMarkRead: item.canMarkRead ? { activity.onMarkRead([item.id]) } : nil)
                    .equatable()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.string("Needs your attention (home)"))
    }

    private func newsZone(_ desk: Desk, news: [HomeNewsRow]) -> some View {
        VStack(alignment: .leading, spacing: ParitySpace.s8) {
            DesignHomeNewsHeader { activity.onMarkRead(desk.finished.map(\.id)) }
            VStack(spacing: 1) {
                ForEach(shownNews(news)) { row in newsRow(row) }
                if news.count > DeskLines.finished {
                    Button(showsAllNews ? L10n.string("Show less") : L10n.format("Show %lld more", news.count - DeskLines.finished)) {
                        showsAllNews.toggle()
                    }
                    .designButton(.quiet, height: 26)
                    .designFocusRing(in: Capsule(), isFocused: isHighlighted(.toggle(.desk(.finished))))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 3)
                }
            }
            .padding(.horizontal, -12)
        }
        .padding(.top, 20)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.string("New replies (home)"))
    }

    @ViewBuilder
    private func newsRow(_ row: HomeNewsRow) -> some View {
        switch row {
        case let .reply(session):
            reply(session)
        case let .family(parent, children):
            let isOpen = openFamilies.contains(parent.id)
            DesignHomeNewsRow(
                harness: parent.harness, title: parent.title, line: L10n.format("%lld subtasks finished", children.count),
                date: children.map(\.updatedAt).max() ?? parent.updatedAt, folds: !isOpen,
                isHighlighted: isHighlighted(.row(.desk(.finished), Self.familyID(parent.id))),
                action: { toggleFamily(parent.id) }, onOpen: { onAction(.openTask(parent.id)) },
                onMarkRead: { activity.onMarkRead(children.map(\.id)) })
            if isOpen { ForEach(children) { reply($0, indent: 23) } }
        }
    }

    private func reply(_ session: SessionRecord, indent: CGFloat = 0) -> some View {
        DesignHomeNewsRow(
            harness: session.harness, title: session.title,
            line: activity.answerLine(session.id) ?? activity.deskPlace(of: session), date: session.updatedAt, indent: indent,
            isHighlighted: isHighlighted(.row(.desk(.finished), session.id.uuidString)),
            isAnswering: replyTaskID == session.id,
            action: {
                let opens = (NSApp.currentEvent?.clickCount ?? 1) > 1 || replyTaskID == session.id
                onAction(opens ? .openTask(session.id) : .reply(session.id))
            },
            onOpen: { onAction(.openTask(session.id)) }, onMarkRead: { activity.onMarkRead([session.id]) })
    }

    @ViewBuilder
    private func running(_ desk: Desk) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            DesignHomeRunningLine(count: max(desk.running, desk.families.count), isOpen: showsRunning,
                                  isHighlighted: isHighlighted(.toggle(.desk(.running)))) { showsRunning.toggle() }
            if showsRunning {
                VStack(spacing: 1) {
                    ForEach(desk.families) { family in
                        DesignHomeFamily(family: family, place: activity.deskPlace(of: family.root),
                                         isHighlighted: isHighlighted(.row(.desk(.running), family.id.uuidString)),
                                         latestTurn: activity.latestTurn, onOpen: { onAction(.openTask($0)) })
                            .equatable()
                    }
                }
                .padding(.horizontal, -12)
            }
        }
    }

    private func shownNews(_ news: [HomeNewsRow]) -> [HomeNewsRow] {
        showsAllNews ? news : Array(news.prefix(DeskLines.finished))
    }

    private static func familyID(_ id: UUID) -> String { "family " + id.uuidString }

    private func toggleFamily(_ id: UUID) {
        if openFamilies.remove(id) == nil { openFamilies.insert(id) }
    }

    private func title(_ date: Date?) {
        guard let homeTitle, homeTitle.compactDate != date else { return }
        homeTitle.compactDate = date
    }

    private func entries(_ desk: Desk, news: [HomeNewsRow]) -> [NewTaskHomeListKeyboard.Entry] {
        typealias Entry = NewTaskHomeListKeyboard.Entry
        let waiting = desk.waiting.map { Entry.row(.desk(.waiting), $0.id.uuidString) }
        let replies = shownNews(news).flatMap { row -> [Entry] in
            switch row {
            case let .reply(session): return [.row(.desk(.finished), session.id.uuidString)]
            case let .family(parent, children):
                let open = openFamilies.contains(parent.id) ? children.map { Entry.row(.desk(.finished), $0.id.uuidString) } : []
                return [.row(.desk(.finished), Self.familyID(parent.id))] + open
            }
        } + (news.count > DeskLines.finished ? [.toggle(.desk(.finished))] : [])
        let running = desk.families.isEmpty ? [] : [Entry.toggle(.desk(.running))]
            + (showsRunning ? desk.families.map { Entry.row(.desk(.running), $0.id.uuidString) } : [])
        return waiting + replies + running
    }

    private func isHighlighted(_ entry: NewTaskHomeListKeyboard.Entry) -> Bool {
        focus.wrappedValue == .desk && keyboard.highlightedEntry == entry
    }

    private func keyboardZones<Content: View>(_ desk: Desk, news: [HomeNewsRow],
                                              @ViewBuilder _ content: () -> Content) -> some View {
        content()
            .focusable(!entries(desk, news: news).isEmpty, interactions: .edit)
            .focused(focus, equals: .desk)
            .focusEffectDisabled()
            .onMacKeyPress(.previousItem) { handle(.up) }
            .onMacKeyPress(.nextItem) { handle(.down) }
            .onMacKeyPress(.chooseItem) { handle(.return) }
            .onKeyPress { press in
                guard MacShortcut.nextGroup.matches(press) || MacShortcut.previousGroup.matches(press) else { return .ignored }
                return handle(.tab)
            }
    }

    private func handle(_ key: NewTaskHomeListKeyboard.Key) -> KeyPress.Result {
        switch keyboard.press(key) {
        case .handled:
            if let entry = keyboard.highlightedEntry, entry.part != .desk { focus.wrappedValue = entry.part }
            return .handled
        case .ignored:
            return .ignored
        case .returnToComposer:
            onReturnToComposer()
            return .handled
        case .perform(.toggle(.desk(.finished))):
            showsAllNews.toggle()
        case .perform(.toggle(.desk(.running))):
            showsRunning.toggle()
        case let .perform(.row(.desk(zone), id)):
            if id.hasPrefix("family "), let parent = UUID(uuidString: String(id.dropFirst(7))) {
                toggleFamily(parent)
            } else if let taskID = UUID(uuidString: id) {
                onAction(zone == .running ? .openTask(taskID) : taskID == replyTaskID ? .openTask(taskID) : .reply(taskID))
            }
        case .perform:
            return .ignored
        }
        return .handled
    }

    private var pullRequestTargets: [TaskPullRequestTarget] {
        NewTaskHomeListsProjection.pullRequestCandidates(folder: nil, sessions: activity.sessions)
            .map { TaskPullRequestTarget(session: $0) }
    }
}
