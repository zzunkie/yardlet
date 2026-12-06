import AppKit
import SwiftUI

enum NewTaskHomeView: String, CaseIterable, Sendable {
    case now
    case projects

    static let key = "YardletHomeView"
}

struct DeskHeaderPlacement: ViewModifier {
    let width: CGFloat

    func body(content: Content) -> some View {
        if width < DeskLayout.twoColumnWidth {
            content
                .frame(maxWidth: NewTaskHomeLayout.composerWidth)
                .padding(.horizontal, NewTaskHomeLayout.inset)
                .frame(maxWidth: .infinity)
                .padding(.top, 14)
                .padding(.bottom, 10)
        } else {
            content
                .modifier(DeskColumnsPlacement())
                .padding(.top, 14)
                .padding(.bottom, 10)
        }
    }
}

struct DeskColumnsPlacement: ViewModifier {
    static let margin: CGFloat = 30
    static let maxWidth = NewTaskHomeLayout.gridWidth + 2 * margin

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: NewTaskHomeLayout.gridWidth)
            .padding(.horizontal, Self.margin)
            .frame(maxWidth: .infinity)
    }
}

struct DeskHeader<Trailing: View>: View {
    let date: Date
    var summary: String?
    @ViewBuilder let trailing: () -> Trailing
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                ViewThatFits(in: .horizontal) {
                    dateText(.dateTime.month(.wide).day().weekday(.wide))
                    dateText(.dateTime.month(.abbreviated).day().weekday(.abbreviated))
                    dateText(.dateTime.month(.abbreviated).day())
                }
                .layoutPriority(1)
                if let summary {
                    Text(summary)
                        .font(.system(size: 13 * interfaceScale))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.horizontal, 10)
        .frame(minHeight: 40)
    }

    private func dateText(_ format: Date.FormatStyle) -> some View {
        Text(date, format: format)
            .font(.system(size: 18 * interfaceScale, weight: .semibold))
            .fixedSize()
            .accessibilityAddTraits(.isHeader)
    }
}

struct NewTaskHomeViewSwitch: View {
    @Binding var selection: NewTaskHomeView

    var body: some View {
        Picker(L10n.string("Home view"), selection: $selection) {
            Text(L10n.string("Now")).tag(NewTaskHomeView.now)
            Text(L10n.string("Projects")).tag(NewTaskHomeView.projects)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }
}

struct DeskHome<Switch: View, Bottom: View>: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let activity: NewTaskHomeActivity
    let size: CGSize
    var replyTaskID: UUID?
    let onAction: (NewTaskHomeAction) -> Void
    @Binding var keyboard: NewTaskHomeListKeyboard
    var focus: FocusState<NewTaskHomeLists.Part?>.Binding
    let onListed: ([NewTaskHomeListKeyboard.Entry]) -> Void
    let onReturnToComposer: () -> Void
    @ViewBuilder let viewSwitch: () -> Switch
    @ViewBuilder let bottom: () -> Bottom

    @Environment(TaskPullRequestMonitor.self) private var pullRequests: TaskPullRequestMonitor?
    @Environment(\.calendarCenter) private var calendarCenter
    @State private var calendarViewer = UUID()
    @State private var places: [DeskZone: [String]] = [:]
    @State private var screenID = UUID()
    @State private var showsAllFinished = false
    @State private var showsRanToday = false
    @State private var showsRecurringToday = false

    var body: some View {
#if DEBUG
        let _ = ViewBodyCensus.note(.desk)
#endif
        let today = DeskProjection.today(of: activity.now)
        let desk = projected(today: today)
        let layout = DeskLayout.choose(width: size.width, calendarOn: calendarOn)
        let entries = entries(desk)
        Group {
            if desk.isQuiet {
                quiet(desk)
            } else {
                switch layout {
                case .one: one(desk)
                case .two: two(desk)
                case .zones: zones(desk)
                }
            }
        }
        .onChange(of: entries, initial: true) { _, entries in onListed(entries) }
        .onChange(of: calendarOn ? today : nil, initial: true) { _, today in
            if let today { calendarCenter?.show(today, for: calendarViewer) } else { calendarCenter?.stopShowing(for: calendarViewer) }
        }
        .onChange(of: DeskPlaces(desk), initial: true) { _, listed in
            for (zone, ids) in listed.zones { places[zone] = NewTaskHomeListsProjection.places(places[zone] ?? [], listing: ids) }
        }
        .task(id: pullRequestTargets) { pullRequests?.showHome(pullRequestTargets, screen: screenID) }
        .onDisappear {
            pullRequests?.showHome([], screen: screenID)
            calendarCenter?.stopShowing(for: calendarViewer)
        }
    }

    private var calendarOn: Bool { calendarCenter?.isEnabled == true }

    private var columnsWidth: CGFloat { min(size.width, DeskColumnsPlacement.maxWidth) }

    private func projected(today: DateInterval) -> Desk {
        var desk = kept(DeskProjection.desk(
            sessions: activity.sessions, details: activity.details, shellBusy: activity.shellBusy,
            archivedParents: activity.archivedParents, agents: activity.agents,
            pullRequest: activity.pullRequest ?? { pullRequests?.pullRequest(for: $0) }, schedules: activity.schedules,
            now: activity.now))
        if calendarOn, let calendarCenter { desk.setEvents(calendarCenter.events(in: today), now: activity.now) }
        return desk
    }

    private func header(_ desk: Desk) -> some View {
        DeskHeader(date: activity.now, summary: Self.summary(desk), trailing: viewSwitch)
    }

    private func two(_ desk: Desk) -> some View {
        VStack(spacing: 0) {
            header(desk)
                .modifier(DeskHeaderPlacement(width: size.width))
            HStack(alignment: .top, spacing: 36) {
                VStack(spacing: 0) {
                    DeskScroll { keyboardZones(desk) { waitingZone(desk, detailLines: 2) } }
                    bottomPane
                }
                .frame(maxWidth: .infinity)
                DeskScroll {
                    VStack(alignment: .leading, spacing: 20) {
                        todayZone(desk)
                        runningZone(desk, showsMembers: true)
                    }
                    .padding(.bottom, 16)
                }
                .frame(width: max(300, (columnsWidth * 0.27).rounded()))
            }
            .modifier(DeskColumnsPlacement())
        }
    }

    private func zones(_ desk: Desk) -> some View {
        VStack(spacing: 0) {
            header(desk)
                .modifier(DeskHeaderPlacement(width: size.width))
            HStack(alignment: .top, spacing: 28) {
                DeskWaitingOverFinished {
                    DeskScroll { keyboardZones(desk) { waitingZone(desk, detailLines: 3) }.padding(.bottom, 16) }
                    if !desk.finished.isEmpty {
                        DeskScroll { finishedZone(desk).padding(.top, 8).padding(.bottom, 16) }
                    }
                }
                .frame(maxWidth: .infinity)
                DeskScroll { familiesZone(desk, showsMembers: true).padding(.bottom, 16) }
                    .frame(width: max(280, (columnsWidth * 0.26).rounded()))
                todayZone(desk, onAxis: true)
                    .frame(width: max(280, (columnsWidth * 0.24).rounded()))
                    .frame(maxHeight: .infinity, alignment: .top)
            }
            .modifier(DeskColumnsPlacement())
            bottomPane
        }
    }

    private func one(_ desk: Desk) -> some View {
        VStack(spacing: 0) {
            header(desk)
                .modifier(DeskHeaderPlacement(width: size.width))
            DeskScroll {
                keyboardZones(desk) {
                    VStack(alignment: .leading, spacing: 18) {
                        waitingZone(desk, detailLines: 1)
                        runningZone(desk, showsMembers: false)
                        todayZone(desk)
                    }
                }
                .padding(.bottom, 12)
            }
            .frame(maxWidth: NewTaskHomeLayout.composerWidth)
            .padding(.horizontal, NewTaskHomeLayout.inset)
            .frame(maxWidth: .infinity)
            bottomPane
                .padding(.horizontal, NewTaskHomeLayout.inset)
        }
    }

    private func quiet(_ desk: Desk) -> some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header(desk)
                    keyboardZones(desk) { todayZone(desk) }
                }
                .frame(maxWidth: NewTaskHomeLayout.composerWidth)
                .padding(.horizontal, NewTaskHomeLayout.inset)
                .padding(.top, max(28, size.height * 0.18))
                .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.top)
            bottomPane
                .padding(.horizontal, NewTaskHomeLayout.inset)
        }
    }

    private var bottomPane: some View {
        VStack(spacing: 10) { bottom() }
            .frame(maxWidth: NewTaskHomeLayout.composerWidth)
            .padding(.top, 12)
            .padding(.bottom, 20)
            .frame(maxWidth: .infinity)
    }

    private func keyboardZones<Content: View>(_ desk: Desk, @ViewBuilder _ content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .focusable(!entries(desk).isEmpty, interactions: .edit)
            .focused(focus, equals: .desk)
            .focusEffectDisabled()
            .onMacKeyPress(.previousItem) { handle(.up, in: desk) }
            .onMacKeyPress(.nextItem) { handle(.down, in: desk) }
            .onMacKeyPress(.chooseItem) { handle(.return, in: desk) }
            .onKeyPress { press in
                guard MacShortcut.nextGroup.matches(press) || MacShortcut.previousGroup.matches(press) else { return .ignored }
                return handle(.tab, in: desk)
            }
    }

    private func waitingZone(_ desk: Desk, detailLines: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            DeskSectionTitle(title: L10n.string("Waiting on you (home)"),
                             count: desk.waiting.isEmpty ? nil : "\(desk.waiting.count)",
                             dotColor: desk.waiting.isEmpty ? nil : .orange)
            if desk.waiting.isEmpty {
                HStack(spacing: 7) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10.5 * interfaceScale, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 14, height: 14)
                    Text(L10n.string("Nothing is waiting on you"))
                        .font(.system(size: 13 * interfaceScale))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .frame(height: 32)
            }
            ForEach(desk.waiting) { item in
                let entry = NewTaskHomeListKeyboard.Entry.row(.desk(.waiting), item.id.uuidString)
                DeskWaitingRow(
                    item: item, place: place(of: item.session), detailLines: detailLines,
                    isHighlighted: isHighlighted(entry), isAnswering: replyTaskID == item.id,
                    answerLine: activity.answerLine, requestLine: activity.requestLine,
                    onChoose: { opens in onAction(Self.action(item.session, opens: opens || replyTaskID == item.id)) },
                    onMarkRead: item.canMarkRead ? { activity.onMarkRead([item.id]) } : nil)
                    .equatable()
            }
        }
    }

    @ViewBuilder
    private func runningZone(_ desk: Desk, showsMembers: Bool) -> some View {
        if !desk.families.isEmpty || !desk.finished.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                familiesZone(desk, showsMembers: showsMembers)
                finishedZone(desk)
                    .padding(.top, desk.families.isEmpty ? 0 : 14)
            }
        }
    }

    @ViewBuilder
    private func familiesZone(_ desk: Desk, showsMembers: Bool) -> some View {
        if !desk.families.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                DeskSectionTitle(title: L10n.string("Running (home)"), count: "\(desk.running)",
                                 dotColor: ParityTheme.accent)
                ForEach(desk.families) { family in
                    let entry = NewTaskHomeListKeyboard.Entry.row(.desk(.running), family.id.uuidString)
                    DeskFamilyView(
                        family: family, place: place(of: family.root), showsMembers: showsMembers,
                        isHighlighted: isHighlighted(entry), latestTurn: activity.latestTurn,
                        onOpen: { onAction(.openTask($0)) })
                        .equatable()
                }
            }
        }
    }

    @ViewBuilder
    private func finishedZone(_ desk: Desk) -> some View {
        if !desk.finished.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                DeskSectionTitle(title: L10n.string("Just finished"), count: "\(desk.finished.count)")
                ForEach(shownFinished(desk)) { session in
                    let entry = NewTaskHomeListKeyboard.Entry.row(.desk(.finished), session.id.uuidString)
                    DeskFinishedRow(
                        session: session, place: place(of: session), isHighlighted: isHighlighted(entry),
                        isAnswering: replyTaskID == session.id, answerLine: activity.answerLine,
                        onChoose: { opens in onAction(Self.action(session, opens: opens || replyTaskID == session.id)) },
                        onMarkRead: { activity.onMarkRead([session.id]) })
                        .equatable()
                }
                if desk.finished.count > DeskLines.finished {
                    NewTaskHomeRow(isHighlighted: isHighlighted(.toggle(.desk(.finished))), showsChevron: false,
                                   action: { showsAllFinished.toggle() }) {
                        Text(showsAllFinished ? L10n.string("Show less")
                             : L10n.format("Show %lld more", desk.finished.count - DeskLines.finished))
                            .font(.system(size: 12 * interfaceScale))
                            .foregroundStyle(.secondary)
                            .padding(.leading, 21)
                    }
                }
            }
        }
    }

    private func todayZone(_ desk: Desk, onAxis: Bool = false) -> some View {
        DeskTodayZone(items: onAxis ? desk.shownToday(showsRecurring: showsRecurringToday)
                          : desk.listedToday(showsRan: showsRanToday, showsRecurring: showsRecurringToday),
                      axis: onAxis ? desk.axisItems(showsRan: showsRanToday, showsRecurring: showsRecurringToday) : [],
                      ran: desk.ranToday, showsRan: showsRanToday,
                      recurring: desk.recurringToday, showsRecurring: showsRecurringToday,
                      left: desk.remainingToday, countsEvents: desk.showsEvents, now: activity.now,
                      onAxis: onAxis,
                      highlighted: focus.wrappedValue == .desk ? keyboard.highlightedEntry : nil,
                      onOpenSchedule: activity.onOpenSchedule, onOpenEvent: { onAction(.openEvent($0)) },
                      onToggleRan: { showsRanToday.toggle() }, onToggleRecurring: { showsRecurringToday.toggle() })
    }

    private func standsInZones(_ desk: Desk) -> Bool {
        !desk.isQuiet && DeskLayout.choose(width: size.width, calendarOn: calendarOn) == .zones
    }

    private func place(of session: SessionRecord) -> String {
        let name = activity.placeName(session)
        return session.parentTaskID == nil ? name : name + " · " + L10n.string("Subtask")
    }

    static func action(_ session: SessionRecord, opens: Bool) -> NewTaskHomeAction {
        opens ? .openTask(session.id) : .reply(session.id)
    }

    private func shownFinished(_ desk: Desk) -> [SessionRecord] {
        showsAllFinished ? desk.finished : Array(desk.finished.prefix(DeskLines.finished))
    }

    private func entries(_ desk: Desk) -> [NewTaskHomeListKeyboard.Entry] {
        let waiting = desk.waiting.map { NewTaskHomeListKeyboard.Entry.row(.desk(.waiting), $0.id.uuidString) }
        let running = desk.families.map { NewTaskHomeListKeyboard.Entry.row(.desk(.running), $0.id.uuidString) }
        let finished = shownFinished(desk).map { NewTaskHomeListKeyboard.Entry.row(.desk(.finished), $0.id.uuidString) }
            + (desk.finished.count > DeskLines.finished ? [.toggle(.desk(.finished))] : [])
        return waiting + (standsInZones(desk) ? finished + running : running + finished) + today(desk)
    }

    private func today(_ desk: Desk) -> [NewTaskHomeListKeyboard.Entry] {
        let row = { (id: String) in NewTaskHomeListKeyboard.Entry.row(.desk(.today), id) }
        let recurring = desk.recurringToday > 0 ? [row(DeskTodayZone.recurringLineID)] : []
        if standsInZones(desk) {
            return desk.todayItems.filter(\.isAllDay).map { row($0.id) }
                + recurring
                + (showsRanToday && desk.ranToday > 0 ? [.toggle(.desk(.today))] : [])
                + desk.axisItems(showsRan: showsRanToday, showsRecurring: showsRecurringToday).map { row($0.id) }
        }
        return desk.listedToday(showsRan: showsRanToday, showsRecurring: showsRecurringToday).map { row($0.id) }
            + recurring
            + (desk.ranToday > 0 ? [.toggle(.desk(.today))] : [])
    }

    private func isHighlighted(_ entry: NewTaskHomeListKeyboard.Entry) -> Bool {
        focus.wrappedValue == .desk && keyboard.highlightedEntry == entry
    }

    private func handle(_ key: NewTaskHomeListKeyboard.Key, in desk: Desk) -> KeyPress.Result {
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
            showsAllFinished.toggle()
            return .handled
        case .perform(.toggle(.desk(.today))):
            showsRanToday.toggle()
            return .handled
        case let .perform(entry):
            guard case let .row(.desk(zone), id) = entry else { return .ignored }
            switch zone {
            case .waiting, .finished:
                guard let taskID = UUID(uuidString: id) else { return .ignored }
                onAction(taskID == replyTaskID ? .openTask(taskID) : .reply(taskID))
            case .running:
                guard let taskID = UUID(uuidString: id) else { return .ignored }
                onAction(.openTask(taskID))
            case .today:
                if id == DeskTodayZone.recurringLineID {
                    showsRecurringToday.toggle()
                    return .handled
                }
                switch desk.todayItems.first(where: { $0.id == id }) {
                case let .run(run): onAction(.openSchedule(run.schedule.id))
                case let .event(event): onAction(.openEvent(event))
                case nil:
                    guard case .ran = desk.axisItems(showsRan: showsRanToday, showsRecurring: showsRecurringToday)
                        .first(where: { $0.id == id }) else { return .ignored }
                    showsRanToday = true
                }
            }
            return .handled
        }
    }

    private func kept(_ desk: Desk) -> Desk {
        var desk = desk
        desk.waiting = NewTaskHomeListsProjection.keepingPlaces(places[.waiting] ?? [], of: desk.waiting) { $0.id.uuidString }
        desk.families = NewTaskHomeListsProjection.keepingPlaces(places[.running] ?? [], of: desk.families) { $0.id.uuidString }
        desk.finished = NewTaskHomeListsProjection.keepingPlaces(places[.finished] ?? [], of: desk.finished) { $0.id.uuidString }
        return desk
    }

    private var pullRequestTargets: [TaskPullRequestTarget] {
        NewTaskHomeListsProjection.pullRequestCandidates(folder: nil, sessions: activity.sessions)
            .map { TaskPullRequestTarget(session: $0) }
    }

    static func summary(_ desk: Desk) -> String {
        var parts = [desk.waiting.isEmpty ? L10n.string("Nothing waiting") : L10n.format("%lld waiting", desk.waiting.count)]
        if desk.running > 0 { parts.append(L10n.format("%lld running now", desk.running)) }
        if desk.remainingToday > 0 {
            parts.append(desk.showsEvents ? L10n.format("%lld left today with the calendar", desk.remainingToday)
                         : L10n.format("%lld left today", desk.remainingToday))
        }
        return parts.joined(separator: " · ")
    }
}

struct DeskScroll<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView { content() }
            .defaultScrollAnchor(.top)
            .overlay(alignment: .bottom) {
                LinearGradient(colors: [ParityTheme.canvas.opacity(0), ParityTheme.canvas], startPoint: .top, endPoint: .bottom)
                    .frame(height: 22)
                    .allowsHitTesting(false)
            }
    }
}

struct DeskWaitingOverFinished: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        let ideal = subviews.reduce(0) { $0 + $1.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }
        guard let height = proposal.height, height.isFinite else { return CGSize(width: width, height: ideal) }
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let waiting = subviews.first else { return }
        guard subviews.count > 1 else {
            waiting.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
            return
        }
        let finished = subviews[1]
        func ideal(_ view: LayoutSubview) -> CGFloat { view.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil)).height }
        let waitingIdeal = ideal(waiting)
        let finishedHeight = min(ideal(finished), max(bounds.height - waitingIdeal, bounds.height / 2))
        let waitingHeight = min(waitingIdeal, bounds.height - finishedHeight)
        waiting.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: waitingHeight))
        finished.place(at: CGPoint(x: bounds.minX, y: bounds.minY + waitingHeight),
                       proposal: ProposedViewSize(width: bounds.width, height: finishedHeight))
    }
}

enum DeskLines {
    static let members = 4
    static let mail = 3
    static let finished = 5
}

private struct DeskPlaces: Equatable {
    let zones: [DeskZone: [String]]

    init(_ desk: Desk) {
        zones = [
            .waiting: desk.waiting.map(\.id.uuidString),
            .running: desk.families.map(\.id.uuidString),
            .finished: desk.finished.map(\.id.uuidString),
        ]
    }
}

struct DeskSectionTitle: View {
    let title: String
    var count: String?
    var dotColor: Color? = nil
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        HStack(alignment: .center, spacing: 7) {
            Circle()
                .fill(dotColor ?? .clear)
                .frame(width: 7 * interfaceScale, height: 7 * interfaceScale)
                .accessibilityHidden(true)
            Text(title).font(.parity(.body, weight: .semibold, scale: interfaceScale))
            if let count {
                Text(count).font(.parity(.caption, weight: .medium, scale: interfaceScale).monospacedDigit()).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 5)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

struct DeskWaitingRow: View, @MainActor Equatable {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.self) private var environment
    let item: DeskWaitingItem
    let place: String
    var detailLines = 2
    var isHighlighted = false
    var isAnswering = false
    let answerLine: (UUID) -> String?
    let requestLine: (SessionRecord) -> NewTaskHomeRequestLine?
    let onChoose: (Bool) -> Void
    let onMarkRead: (() -> Void)?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.item == rhs.item && lhs.place == rhs.place && lhs.detailLines == rhs.detailLines
            && lhs.isHighlighted == rhs.isHighlighted && lhs.isAnswering == rhs.isAnswering
            && (lhs.onMarkRead != nil) == (rhs.onMarkRead != nil)
    }

    var body: some View {
#if DEBUG
        let _ = ViewBodyCensus.note(.deskRow)
#endif
        let request = requestDetail
        NewTaskHomeRow(isHighlighted: isHighlighted, isAnswering: isAnswering, symbol: "arrowshape.turn.up.left",
                       markRead: onMarkRead, action: { onChoose((NSApp.currentEvent?.clickCount ?? 1) > 1) }) {
            HStack(alignment: .center, spacing: 9) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(statusBarColor(request))
                    .frame(width: 3)
                    .padding(.vertical, 2)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    ViewThatFits(in: .horizontal) {
                        firstLine(showsPlace: true, request: request)
                        firstLine(showsPlace: false, request: request)
                    }
                    if let detail = detail(request) {
                        detailText(detail)
                            .padding(.leading, 21)
                    }
                }
            }
            .padding(.vertical, 6)
        }
        .accessibilityAddTraits(isAnswering ? .isSelected : [])
    }

    private func statusBarColor(_ request: NewTaskHomeRequestLine?) -> Color {
        switch item.kind {
        case let .request(status): status.asking(request) == .awaitingApproval ? .green : .orange
        case .stopped(.failed), .checksFailed: .red
        case .stopped: .orange
        case .report: ParityTheme.accent
        }
    }

    private var requestDetail: NewTaskHomeRequestLine? {
        if case .request = item.kind { return requestLine(item.session) }
        return nil
    }

    private func readableLabelColor(_ request: NewTaskHomeRequestLine?) -> Color {
        ThemeContrast.readableTint(statusBarColor(request), over: ThemeSurface.canvas.resolve(in: environment), in: environment)
    }

    private func firstLine(showsPlace: Bool, request: NewTaskHomeRequestLine?) -> some View {
        HStack(spacing: 7) {
            mark(request).accessibilityHidden(true)
            Text(label(request))
                .font(.parity(.caption, weight: .semibold, scale: interfaceScale))
                .foregroundStyle(readableLabelColor(request))
                .lineLimit(1)
                .fixedSize()
            HarnessIdentityIcon(harness: item.session.harness, size: 14)
                .accessibilityLabel(item.session.harness.displayName)
            Text(item.session.title)
                .font(.parity(.control, weight: .medium, scale: interfaceScale))
                .lineLimit(1)
                .layoutPriority(1)
            if showsPlace {
                Text(place)
                    .font(.parity(.caption, scale: interfaceScale))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
            }
            Spacer(minLength: 8)
            NewTaskHomeTime(date: item.session.updatedAt)
        }
    }

    @ViewBuilder
    private func mark(_ request: NewTaskHomeRequestLine?) -> some View {
        if let status = item.status {
            SidebarTaskStatusView(status: status.asking(request))
        } else {
            Image(systemName: "xmark.circle")
                .font(.system(size: 10.5 * interfaceScale, weight: .semibold))
                .foregroundStyle(.red)
                .frame(width: 14, height: 14)
        }
    }

    private func label(_ request: NewTaskHomeRequestLine?) -> String {
        switch item.kind {
        case let .request(status): status.asking(request).homeName
        case let .stopped(status): status.homeName
        case .checksFailed: L10n.string("Checks failed")
        case .report: L10n.string("Coordinator report")
        }
    }

    private func detail(_ request: NewTaskHomeRequestLine?) -> (text: String, isCommand: Bool)? {
        switch item.kind {
        case .request:
            return request.map { ($0.text, $0.kind == .command) }
        case let .stopped(status):
            return status.homeDetail.map { ($0, false) }
        case let .checksFailed(pullRequest):
            return (L10n.format("Pull request #%lld: checks failed", pullRequest.number), false)
        case .report:
            return answerLine(item.session.id).map { ($0, false) }
        }
    }

    @ViewBuilder
    private func detailText(_ detail: (text: String, isCommand: Bool)) -> some View {
        if detail.isCommand {
            Text(detail.text)
                .font(.system(size: ParityType.caption.size * interfaceScale, design: .monospaced)).fontDesign(nil)
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(ParityTheme.subtleFill, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(ParityTheme.separator, lineWidth: 1)
                        .allowsHitTesting(false)
                }
        } else {
            Text(detail.text)
                .font(.parity(.caption, scale: interfaceScale))
                .foregroundStyle(.secondary)
                .lineLimit(detailLines)
                .truncationMode(.tail)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct DeskFamilyView: View, @MainActor Equatable {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let family: DeskFamily
    let place: String
    var showsMembers = true
    var isHighlighted = false
    let latestTurn: (UUID) -> TaskLatestTurn?
    let onOpen: (UUID) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.family == rhs.family && lhs.place == rhs.place && lhs.showsMembers == rhs.showsMembers
            && lhs.isHighlighted == rhs.isHighlighted
    }

    var body: some View {
#if DEBUG
        let _ = ViewBodyCensus.note(.deskRow)
#endif
        VStack(alignment: .leading, spacing: 0) {
            NewTaskHomeRow(isHighlighted: isHighlighted, action: { onOpen(family.root.id) }) {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 7) {
                        familyMark.accessibilityHidden(true)
                        HarnessIdentityIcon(harness: family.root.harness, size: 14)
                            .accessibilityLabel(family.root.harness.displayName)
                        Text(family.root.title)
                            .font(.system(size: 13 * interfaceScale, weight: .medium))
                            .lineLimit(1)
                        Spacer(minLength: 6)
                        if family.members.isEmpty, family.status.map(DeskProjection.runs) == true,
                           let since = latestTurn(family.root.id)?.startedAt {
                            NewTaskHomeElapsed(since: since)
                        }
                    }
                    Text(([place] + Self.facts(family)).joined(separator: " · "))
                        .font(.system(size: 12 * interfaceScale))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .padding(.leading, 21)
                }
                .padding(.vertical, 4)
            }
            if showsMembers, !family.members.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(family.members.prefix(DeskLines.members)) { member in
                        memberLine(member)
                    }
                }
                .overlay(alignment: .topLeading) {
                    Rectangle().fill(ParityTheme.separator).frame(width: 1).padding(.leading, 17).padding(.bottom, 12)
                }
            }
        }
    }

    @ViewBuilder
    private var familyMark: some View {
        if let status = family.status {
            SidebarTaskStatusView(status: status)
        } else {
            Circle().strokeBorder(.tertiary, lineWidth: 1).frame(width: 7, height: 7).frame(width: 14, height: 14)
        }
    }

    private func memberLine(_ member: DeskFamily.Member) -> some View {
        Button { onOpen(member.id) } label: {
            HStack(spacing: 7) {
                SidebarTaskStatusView(status: member.status).accessibilityHidden(true)
                Text(member.session.title)
                    .font(.parity(.caption, scale: interfaceScale))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if DeskProjection.runs(member.status) {
                    if let since = latestTurn(member.id)?.startedAt { NewTaskHomeElapsed(since: since) }
                } else {
                    Text(member.status.homeName)
                        .font(.parity(.caption, scale: interfaceScale))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(maxWidth: 120, alignment: .trailing)
                }
            }
            .padding(.leading, 31)
            .padding(.trailing, 10)
            .frame(height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .parityPointer()
        .accessibilityLabel(member.session.title + ", " + member.status.accessibilityName)
    }

    static func facts(_ family: DeskFamily) -> [String] {
        var facts: [String] = []
        func count(_ value: Int, _ key: String) { if value > 0 { facts.append(L10n.format(key, value)) } }
        if family.members.isEmpty {
            if let status = family.status, !DeskProjection.runs(status) { facts.append(status.homeName) }
        } else {
            let statuses = family.members.map(\.status) + [family.status].compactMap { $0 }
            count(family.running, "%lld running in the family")
            count(statuses.filter { $0 == .awaitingApproval }.count, "%lld to approve")
            count(statuses.filter { $0 == .needsInput }.count, "%lld to answer")
            count(statuses.filter { $0 == .waitingInBrowser }.count, "%lld in the browser")
        }
        if family.agents == 1 { facts.append(L10n.string("1 agent")) } else { count(family.agents, "%lld agents") }
        return facts
    }
}

struct DeskFinishedRow: View, @MainActor Equatable {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let session: SessionRecord
    let place: String
    var isHighlighted = false
    var isAnswering = false
    let answerLine: (UUID) -> String?
    let onChoose: (Bool) -> Void
    let onMarkRead: () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.session == rhs.session && lhs.place == rhs.place && lhs.isHighlighted == rhs.isHighlighted
            && lhs.isAnswering == rhs.isAnswering
    }

    var body: some View {
#if DEBUG
        let _ = ViewBodyCensus.note(.deskRow)
#endif
        NewTaskHomeRow(isHighlighted: isHighlighted, isAnswering: isAnswering, symbol: "arrowshape.turn.up.left",
                       markRead: onMarkRead, action: { onChoose((NSApp.currentEvent?.clickCount ?? 1) > 1) }) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 7) {
                    SidebarTaskStatusView(status: .unread).accessibilityHidden(true)
                    HarnessIdentityIcon(harness: session.harness, size: 14)
                        .accessibilityLabel(session.harness.displayName)
                    Text(session.title)
                        .font(.system(size: 13 * interfaceScale, weight: .semibold))
                        .lineLimit(1)
                        .layoutPriority(1)
                    Spacer(minLength: 6)
                    NewTaskHomeTime(date: session.updatedAt)
                }
                Text(([place] + [answerLine(session.id)].compactMap { $0 }).joined(separator: " · "))
                    .font(.system(size: 12 * interfaceScale))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.leading, 21)
            }
            .padding(.vertical, 4)
        }
        .accessibilityAddTraits(isAnswering ? .isSelected : [])
    }
}

struct DeskTodayZone: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let items: [DeskTodayItem]
    var axis: [DeskAxisItem] = []
    var ran = 0
    var showsRan = false
    var recurring = 0
    var showsRecurring = false
    let left: Int
    var countsEvents = false
    let now: Date
    var onAxis = false
    var highlighted: NewTaskHomeListKeyboard.Entry?
    let onOpenSchedule: (UUID) -> Void
    let onOpenEvent: (CalendarEvent) -> Void
    var onToggleRan: () -> Void = {}
    var onToggleRecurring: () -> Void = {}
    @Environment(\.mailbox) private var mailbox
    @Environment(\.calendarCenter) private var calendarCenter

    var body: some View {
        let mail = mailbox?.isEnabled == true ? DeskProjection.unreadMail(mailbox?.threads ?? []) : []
        let colors = calendarCenter.map(CalendarColors.byCalendar) ?? [:]
        if onAxis {
            let day = DeskProjection.today(of: now)
            VStack(alignment: .leading, spacing: 0) {
                title
                if !mail.isEmpty { mailBlock(mail, compact: true) }
                ForEach(items.filter(\.isAllDay)) { line($0, colors: colors) }
                if recurring > 0 { recurringLine }
                if showsRan, ran > 0 { ranLine }
                DeskTimeAxis(items: axis, colors: colors, minute: Calendar.current.startOfMinute(now),
                             day: day, highlighted: highlightedID, onOpenEvent: onOpenEvent, onOpenSchedule: onOpenSchedule,
                             onShowRan: onToggleRan)
                    .equatable()
                    .padding(10)
                    .background(ParityTheme.elevated, in: RoundedRectangle(cornerRadius: ParityRadius.surface, style: .continuous))
                    .parityElevatedSurface(cornerRadius: ParityRadius.surface)
                    .padding(.top, 8)
                    .padding(.bottom, 16)
            }
        } else if !items.isEmpty || ran > 0 || recurring > 0 || !mail.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                title
                ForEach(items) { line($0, colors: colors) }
                if recurring > 0 { recurringLine }
                if ran > 0 { ranLine }
                if !mail.isEmpty {
                    mailBlock(mail, compact: false).padding(.top, items.isEmpty && ran == 0 && recurring == 0 ? 0 : 8)
                }
            }
        }
    }

    static let recurringLineID = "recurring"

    private var recurringLine: some View {
        NewTaskHomeRow(isHighlighted: highlightedID == Self.recurringLineID, showsChevron: false,
                       action: onToggleRecurring) {
            timeText("")
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 10.5 * interfaceScale, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 14)
            Text(showsRecurring ? L10n.string("Fold recurring runs")
                 : L10n.format("%lld recurring runs left", recurring))
                .font(.system(size: 13 * interfaceScale))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
    }

    private var ranLine: some View {
        NewTaskHomeRow(isHighlighted: highlighted == .toggle(.desk(.today)), showsChevron: false, action: onToggleRan) {
            timeText("")
            Image(systemName: "clock")
                .font(.system(size: 10.5 * interfaceScale, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 14)
            Text(showsRan ? L10n.string("Show less") : L10n.format("%lld of today's runs already ran", ran))
                .font(.system(size: 12 * interfaceScale))
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
    }

    private var title: some View {
        DeskSectionTitle(title: L10n.string("Today"), count: left == 0 ? nil
                         : countsEvents ? L10n.format("%lld left with the calendar", left) : L10n.format("%lld left", left))
    }

    private var highlightedID: String? {
        guard case let .row(.desk(.today), id) = highlighted else { return nil }
        return id
    }

    @ViewBuilder
    private func line(_ item: DeskTodayItem, colors: [CalendarKey: Color]) -> some View {
        switch item {
        case let .run(run): runLine(run)
        case let .event(event): eventLine(event, color: colors[event.id.calendar] ?? ParityTheme.accent)
        }
    }

    private func runLine(_ run: DeskScheduledRun) -> some View {
        let isPast = run.kind != .upcoming
        return NewTaskHomeRow(isHighlighted: highlightedID == run.id, showsChevron: false,
                              action: { onOpenSchedule(run.schedule.id) }) {
            timeText(Self.time(run.at))
            Image(systemName: "clock")
                .font(.system(size: 10.5 * interfaceScale, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 14)
            titleText(run.schedule.name, isPast: isPast)
            Spacer(minLength: 6)
            Text(Self.note(run.kind))
                .font(.system(size: 12 * interfaceScale))
                .foregroundStyle(run.kind == .failed ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                .fixedSize()
        }
    }

    private func eventLine(_ event: CalendarEvent, color: Color) -> some View {
        let isPast = event.end <= now
        let start = max(event.start, DeskProjection.today(of: now).start)
        return NewTaskHomeRow(isHighlighted: highlightedID == DeskTodayItem.eventID(event.id), showsChevron: false,
                              action: { onOpenEvent(event) }) {
            timeText(event.isAllDay ? L10n.string("All day") : Self.time(start))
            RoundedRectangle(cornerRadius: 1.5)
                .fill(color.opacity(isPast ? 0.45 : 1))
                .frame(width: 3, height: 14)
                .frame(width: 14)
            titleText(CalendarText.title(event), isPast: isPast)
            Spacer(minLength: 6)
            ViewThatFits(in: .horizontal) {
                noteText(Self.note(event, now: now))
                if event.awaitsAnswer, !isPast { noteText(L10n.string("Not replied")) }
            }
        }
    }

    private func noteText(_ note: String) -> some View {
        Text(note)
            .font(.system(size: 12 * interfaceScale))
            .foregroundStyle(.secondary)
            .fixedSize()
    }

    private func timeText(_ time: String) -> some View {
        Text(time)
            .font(.system(size: 12 * interfaceScale).monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .frame(width: 44, alignment: .leading)
    }

    private func titleText(_ title: String, isPast: Bool) -> some View {
        Text(title)
            .font(.system(size: 13 * interfaceScale))
            .foregroundStyle(isPast ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
            .lineLimit(1)
            .layoutPriority(1)
    }

    private func mailBlock(_ mail: [MailThreadSummary], compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "envelope")
                    .font(.system(size: 11 * interfaceScale, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 14)
                Text(L10n.string("Unread mail")).font(.system(size: 13 * interfaceScale, weight: .medium))
                Text(verbatim: "\(mail.count)").font(.system(size: 13 * interfaceScale).monospacedDigit()).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .accessibilityElement(children: .combine)
            if !compact {
                ForEach(mail.prefix(DeskLines.mail)) { thread in
                    let sender = thread.senders.first ?? MailAddress(name: nil, address: thread.id.threadID)
                    HStack(spacing: 7) {
                        MailSenderInitial(address: sender, size: 18 * interfaceScale)
                        Text(sender.name ?? sender.address)
                            .font(.system(size: 12 * interfaceScale, weight: .semibold))
                            .lineLimit(1)
                            .fixedSize()
                        Text(thread.subject)
                            .font(.system(size: 12 * interfaceScale))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.leading, 22)
                    .padding(.trailing, 10)
                    .frame(height: 26)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    static func time(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    static func note(_ kind: DeskScheduledRun.Kind) -> String {
        switch kind {
        case .ran: L10n.string("Ran")
        case .failed: L10n.string("Failed")
        case .upcoming: L10n.string("Scheduled")
        }
    }

    static func note(_ event: CalendarEvent, now: Date) -> String {
        let when: String? = if event.end <= now {
            L10n.string("Event ended")
        } else if event.isAllDay {
            nil
        } else if event.start <= now {
            L10n.string("Event under way")
        } else {
            soon.localizedString(for: event.start, relativeTo: now)
        }
        guard event.awaitsAnswer, event.end > now else { return when ?? "" }
        return [L10n.string("Not replied"), when].compactMap { $0 }.joined(separator: " · ")
    }

    private static let soon = RelativeDateTimeFormatter()
}
