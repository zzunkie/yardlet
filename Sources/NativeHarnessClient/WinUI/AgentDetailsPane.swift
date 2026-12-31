import Foundation
import Observation
import UWP
import WinUI

@MainActor
final class AgentDetailsPane {
    struct Doors {
        var close: @MainActor () -> Void
        var openWeb: @MainActor (URL) -> Bool
    }

    private typealias Part = PersonalAgentDetails.Part

    private struct Profile: Equatable {
        var look: AgentAvatar.Look
        var motion: PersonalAgentSpriteLayout.Motion
        var account: String?
        var isPaused: Bool
    }

    private struct Activity: Equatable {
        enum More: Equatable { case none, ready, loading, failed }
        var items: Part<[PersonalAgentActivity]>
        var more = More.none
        var opened: String?
    }

    private struct Tasks: Equatable {
        var threads: Part<[PersonalAgentThread]>
        var computers: [PersonalAgentComputer]?
        var opened: String?
        var showsAll: Bool
    }

    private struct Schedules: Equatable {
        var items: Part<[PersonalAgentSchedule]>
        var showsAll: Bool
    }

    private struct Memory: Equatable {
        var files: Part<[PersonalAgentMemoryFile]>
        var saving: Set<PersonalAgentMemoryFile.Kind>
        var failures: [PersonalAgentMemoryFile.Kind: PersonalAgentFailure]
    }

    private struct Outputs: Equatable {
        var items: [PersonalAgentOutput]
        var count: Int
        var isLooking: Bool
        var problem: String?
        var detail: String?
        var hasEarlier: Bool
        var isOpening: Bool
        var failed: Failed?
    }

    struct UnreadActivity: Equatable {
        let refresh: Int
        let cursor: String

        @MainActor init?(_ details: PersonalAgentDetails?) {
            guard let details, let cursor = details.activityCursor else { return nil }
            refresh = details.refreshEpoch
            self.cursor = cursor
        }
    }

    private struct Failed: Equatable {
        var id: String
        var failure: PersonalAgentFailure
    }

    private struct Reading: Equatable {
        var agent: PersonalAgentIdentity
        var profile: Profile
        var activity: Activity?
        var tasks: Tasks?
        var schedules: Schedules?
        var computers: Part<[PersonalAgentComputer]>?
        var memory: Memory?
        var outputs: Outputs?
    }

    private enum List { case tasks, schedules }

    let view = ScrollViewer()
    var isRaised = false {
        didSet { if isRaised != oldValue { fitRaised() } }
    }

    private static let moreKey = "more activity"
    private static let moreOutputsKey = "more outputs"
    private static let earlierOutputsKey = "earlier outputs"
    private static let retryOutputsKey = "retry outputs"
    private static let rowLimit = 5
    private static let outputStep = 3
    private let agents: PersonalAgentsWindowState
    private let files: AgentFiles
    private let doors: Doors
    private let log: QAEventLog
    private let stack = StackPanel()
    private let avatar = AgentAvatar(size: 40, plays: true)
    private let name = ComposerParts.label("", size: 13, color: WindowsTheme.text, weight: 600)
    private let account = MiddleLabel(size: RailCards.textSize, weight: 400)
    private let paused = RailCards.words(L10n.string("Paused"), color: WindowsTheme.secondaryText)
    private let close: Button
    private lazy var activity = AgentCard<Activity>(L10n.string("Activity")) { [weak self] in self?.rows(of: $0) }
    private lazy var tasks = AgentCard<Tasks>(L10n.string("Codex tasks")) { [weak self] in self?.rows(of: $0) }
    private lazy var schedules = AgentCard<Schedules>(L10n.string("Scheduled")) { [weak self] in self?.rows(of: $0) }
    private lazy var computers = AgentCard<Part<[PersonalAgentComputer]>>(L10n.string("Computers")) { [weak self] in
        self?.computerRows($0)
    }
    private lazy var memory = AgentCard<Memory>(L10n.string("Agent memory")) { [weak self] in self?.rows(of: $0) }
    private lazy var outputs = AgentCard<Outputs>(L10n.string("Outputs")) { [weak self] in self?.rows(of: $0) }
    private var editor: AgentMemoryEditor?
    private var showing: PersonalAgentIdentity?
    private var shown: Reading?
    private var showsAll: Set<List> = []
    private var outputCount = AgentDetailsPane.outputStep
    private var failed: Failed?
    private var lookingBy: String?
    private var unreadActivity: UnreadActivity?
    private var activityBefore: Set<String>?
    private var startedOutputs: ObjectIdentifier?
    private var isFollowing = false
    private var reads = 0
    private let ages = [RailTicks(), RailTicks(), RailTicks()]
    private let clock = PageClock()

    private var center: PersonalAgentCenter { agents.center }

    init(_ agents: PersonalAgentsWindowState, files: AgentFiles, doors: Doors, log: QAEventLog) {
        self.agents = agents
        self.files = files
        self.doors = doors
        self.log = log
        close = AgentParts.headerButton(ConversationStyle.Glyph.cancel, name: L10n.string("Hide details"), size: 11)
        close.verticalAlignment = .top
        close.click.addHandler { [weak self] _, _ in self?.doors.close() }
        stack.spacing = Double(SessionRailPlacement.cardSpacing)
        stack.children.append(AgentCardFrame.make(profileLine(), padding: 12))
        for card in [activity.view, tasks.view, schedules.view, computers.view, memory.view, outputs.view] {
            stack.children.append(card)
        }
        view.content = stack
        view.verticalScrollBarVisibility = .auto
        view.horizontalScrollBarVisibility = .disabled
        try? AutomationProperties.setName(view, L10n.string("Details"))
        fitRaised()
    }

    func show(_ identity: PersonalAgentIdentity) {
        guard !isFollowing || identity != showing else { return }
        if identity != showing {
            showing = identity
            showsAll = []
            outputCount = Self.outputStep
            failed = nil
            lookingBy = nil
            unreadActivity = nil
            activityBefore = nil
            editor = nil
            memory.show(nil)
            _ = try? view.changeView(nil, 0, nil, true)
        }
        isFollowing = true
        avatar.isPaused = false
        follow()
        showAges()
        clock.start { [weak self] in self?.showAges() }
    }

    private func showAges() {
        for ticks in ages { for update in ticks.everyHalfMinute { update() } }
    }

    func focus() {
        try? view.updateLayout()
        _ = try? close.focus(.programmatic)
    }

    func hide() {
        reads += 1
        isFollowing = false
        clock.stop()
        avatar.isPaused = true
    }

    private func profileLine() -> Grid {
        let words = StackPanel()
        words.spacing = 2
        words.verticalAlignment = .center
        for part in [name, account.view, paused] { words.children.append(part) }
        let line = Grid()
        line.columnSpacing = 12
        SidebarStyle.columns(line, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        for (column, part) in ([avatar.view, words, close] as [FrameworkElement]).enumerated() {
            try? Grid.setColumn(part, Int32(column))
            line.children.append(part)
        }
        return line
    }

    private func fitRaised() {
        stack.margin = Thickness(left: isRaised ? 12 : 4, top: 12, right: 12, bottom: 16)
        ConnectorSetupParts.show(close, when: isRaised)
        let fill = isRaised ? WindowsTheme.raisedCardFill.brush : SidebarStyle.clear
        for index in 0..<stack.children.size { (stack.children.getAt(index) as? Border)?.background = fill }
    }

    private func follow() {
        guard isFollowing else { return }
        reads += 1
        let current = reads
        let next = withObservationTracking { read() } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, current == self.reads else { return }
                self.follow()
            }
        }
        guard let next else { return }
        draw(next)
        center.startThreads()
        guard let outputs = center.details?.outputs, startedOutputs != ObjectIdentifier(outputs) else { return }
        startedOutputs = ObjectIdentifier(outputs)
        center.startOutputs()
    }

    private func read() -> Reading? {
        guard let agent = center.selected, agent.id == showing else { return nil }
        let details = center.details, can = agent.capabilities
        let opened = center.activityReading.flatMap { $0.agentID == agent.id ? $0.activity.id : nil }
        var next = Reading(agent: agent.id, profile: Profile(
            look: .init(agent, in: center), motion: center.motion(for: agent), account: agents.accountTitle,
            isPaused: center.isPaused(agent)))
        if can.contains(.cloudActivity) {
            next.activity = Activity(items: details?.activity ?? .loading, opened: opened)
            if let asked = UnreadActivity(details) {
                next.activity?.more = details?.isLoadingMoreActivity == true ? .loading : asked == unreadActivity ? .failed : .ready
            }
        }
        if can.contains(.threads), let threads = details?.threads {
            next.tasks = Tasks(threads: threads.state, computers: details?.computers.value, opened: opened,
                               showsAll: showsAll.contains(.tasks))
        }
        if can.contains(.schedules) {
            next.schedules = Schedules(items: details?.schedules ?? .loading, showsAll: showsAll.contains(.schedules))
        }
        if can.contains(.computers), agent.rootThreadID != nil { next.computers = details?.computers ?? .loading }
        if can.contains(.memoryFiles) {
            next.memory = Memory(files: details?.memory ?? .loading, saving: details?.savingMemory ?? [],
                                 failures: details?.memoryFailures ?? [:])
        }
        if can.contains(.attachments), let outputs = details?.outputs {
            let problem = PersonalAgentDetailWords.outputsProblem(outputs)
            next.outputs = Outputs(items: outputs.items, count: outputCount, isLooking: outputs.isLooking,
                                   problem: problem?.words, detail: problem?.detail, hasEarlier: outputs.hasEarlier,
                                   isOpening: files.isOpening, failed: failed)
        }
        return next
    }

    private func draw(_ next: Reading) {
        guard next != shown else { return }
        let old = shown
        shown = next
        if old?.profile != next.profile {
            avatar.show(next.profile.look, motion: next.profile.motion)
            name.text = next.profile.look.name
            account.show(next.profile.account ?? "")
            ConnectorSetupParts.show(account.view, when: next.profile.account != nil)
            ConnectorSetupParts.show(paused, when: next.profile.isPaused)
        }
        activity.show(next.activity)
        tasks.show(next.tasks)
        schedules.show(next.schedules)
        computers.show(next.computers)
        memory.show(next.memory)
        outputs.show(next.outputs)
        if old?.agent != next.agent { log.write("agent details: \(QAEventLog.masked(next.profile.look.name))") }
    }

    private func part<Value: Equatable>(_ part: Part<Value>, empty: String? = nil, rows: (Value) -> UIElement?) -> UIElement? {
        switch part {
        case .loading:
            let ring = ConversationStyle.spinner(size: 14)
            ring.horizontalAlignment = .left
            return ring
        case let .failed(failure): return problem(failure)
        case let .loaded(value):
            return rows(value) ?? empty.map { RailCards.words($0, color: WindowsTheme.secondaryText) }
        }
    }

    private func problem(_ failure: PersonalAgentFailure) -> UIElement {
        Self.problem(L10n.string("Could not load this."), failure.message) { [center] in center.refreshDetails() }
    }

    private static func problem(_ words: String, _ detail: String?, isStacked: Bool = false, key: String? = nil,
                                retry: @escaping @MainActor () -> Void) -> FrameworkElement {
        let text = RailCards.words(words, color: WindowsTheme.secondaryText)
        WholeWords.wrap(text)
        HoverHint.show(detail, on: text)
        let again = RailCards.textButton(L10n.string("Try again"), action: retry)
        if let key { KeptKeyboard.name(again, key) }
        if isStacked { return RailCards.stack([text, again]) }
        let line = Grid()
        line.columnSpacing = 6
        line.horizontalAlignment = .left
        SidebarStyle.columns(line, [SidebarStyle.star, SidebarStyle.auto])
        again.margin = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        again.verticalAlignment = .center
        try? Grid.setColumn(again, 1)
        line.children.append(text)
        line.children.append(again)
        return line
    }

    private static func ago(_ date: Date?, _ ticks: RailTicks) -> [TextBlock] {
        guard let date else { return [] }
        let label = RailCards.words("", color: WindowsTheme.tertiaryText)
        let update = { label.text = RelativeTime.ago(date, relativeTo: Date(), named: true) }
        update()
        ticks.add(eachSecond: false, update)
        return [label]
    }

    private static func note(_ words: String, offersWhole: Bool = true) -> Grid {
        RailCards.middle(words, color: WindowsTheme.secondaryText, offersWhole: offersWhole)
    }

    private static func line(_ glyph: String, _ title: String, below: String?, trailing: [TextBlock] = [],
                             offersWhole: Bool = true) -> Grid {
        guard let below else { return RailCards.row(glyph, title, trailing: trailing, offersWhole: offersWhole) }
        let words = RailCards.stack([RailCards.words(title), note(below, offersWhole: offersWhole)], spacing: 1)
        let line = RailCards.row(glyph, words, trailing: trailing)
        for time in trailing { time.verticalAlignment = .top }
        if let mark = line.children.getAt(0) as? FontIcon {
            mark.verticalAlignment = .top
            mark.margin = Thickness(left: 0, top: 2, right: 0, bottom: 0)
        }
        return line
    }

    private static func opening(_ line: Grid, name: String, help: String, status: [String?], isOpened: Bool,
                                room: Double = 0, action: @escaping @MainActor () -> Void) -> Button {
        let button = SidePanelParts.row(line, name: name, isSelected: isOpened, action: action)
        button.margin = Thickness(left: -8, top: 0, right: -8, bottom: 0)
        button.padding = Thickness(left: 8, top: room, right: 8, bottom: room)
        button.minHeight = 24
        button.cornerRadius = ConversationStyle.corners(8)
        let states = status + [isOpened ? L10n.string("Selected") : nil]
        try? AutomationProperties.setItemStatus(button, states.compactMap { $0 }.joined(separator: ", "))
        HoverHint.show(help, on: button)
        return button
    }

    private func limited(_ rows: [UIElement], _ list: List, showsAll: Bool) -> StackPanel {
        let firstNew = rows.dropFirst(Self.rowLimit).first.flatMap { $0 as? Button }.map(KeptKeyboard.id)
        let stack = RailCards.stack(showsAll ? rows : Array(rows.prefix(Self.rowLimit)))
        if !showsAll, rows.count > Self.rowLimit {
            let title = L10n.format("Show %lld more", Int64(rows.count - Self.rowLimit))
            stack.children.append(RailCards.textButton(title) { [weak self] in
                if list == .tasks { self?.tasks.next = firstNew }
                self?.showsAll.insert(list)
                self?.follow()
            })
        }
        return stack
    }

    private func rows(of reading: Activity) -> UIElement? {
        let ticks = ages[0]
        ticks.clear()
        return part(reading.items, empty: L10n.string("No activity yet")) { items in
            guard !items.isEmpty else { return nil }
            if let before = activityBefore, let new = items.first(where: { !before.contains($0.id) }) {
                activityBefore = nil
                activity.next = Self.key(new)
            }
            let stack = RailCards.stack(items.map { item in
                let line = RailCards.row(AgentParts.glyph(item), item.title, trailing: Self.ago(item.updatedAt, ticks),
                                         offersWhole: false)
                let button = Self.opening(line, name: item.title,
                             help: item.preview ?? item.title, status: [PersonalAgentDetailWords.status(item)],
                             isOpened: item.id == reading.opened) { [center] in center.openActivity(item.id) }
                KeptKeyboard.name(button, Self.key(item))
                return button
            })
            if reading.more == .failed {
                stack.children.append(Self.problem(L10n.string("Could not load this."), nil, key: Self.moreKey) { [weak self] in
                    self?.loadMoreActivity()
                })
            } else if reading.more != .none {
                let more = RailCards.textButton(L10n.string("Show more")) { [weak self] in self?.loadMoreActivity() }
                KeptKeyboard.name(more, Self.moreKey)
                PressUnderWay.show(reading.more == .loading, on: more)
                stack.children.append(more)
            }
            return stack
        }
    }

    private func loadMoreActivity() {
        guard let details = center.details, !details.isLoadingMoreActivity, let asked = UnreadActivity(details) else { return }
        activityBefore = Set((details.activity.value ?? []).map(\.id))
        Task { [weak self, center] in
            await center.loadMoreActivity()
            guard let self, center.details === details else { return }
            let isUnread = asked == UnreadActivity(details)
            if isUnread { self.unreadActivity = asked }
            self.follow()
            self.activityBefore = nil
            guard isUnread else { return }
            ScreenReader.say(L10n.string("Could not load this."), from: self.activity.view)
        }
    }

    private func rows(of reading: Tasks) -> UIElement? {
        ages[1].clear()
        if reading.threads == .loading { return nil }
        return part(reading.threads) { threads in
            let tasks = threads.filter { $0.kind == .task }
            guard !tasks.isEmpty else { return nil }
            return limited(tasks.map { row($0, reading) }, .tasks, showsAll: reading.showsAll)
        }
    }

    private func row(_ thread: PersonalAgentThread, _ reading: Tasks) -> UIElement {
        let activity = thread.activity
        let place = PersonalAgentThreadPlace(thread, computers: reading.computers)?.text
        let line = Self.line(AgentParts.glyph(activity), thread.displayTitle, below: place,
                             trailing: Self.ago(activity.updatedAt, ages[1]), offersWhole: false)
        let button = Self.opening(line, name: thread.displayTitle, help: thread.preview ?? thread.displayTitle,
                                  status: [place, PersonalAgentDetailWords.status(activity)],
                                  isOpened: thread.id == reading.opened, room: 2) { [center] in center.openThread(thread.id) }
        KeptKeyboard.name(button, "task \(thread.id)")
        return button
    }

    private func rows(of reading: Schedules) -> UIElement? {
        part(reading.items, empty: L10n.string("No scheduled tasks.")) { items in
            guard !items.isEmpty else { return nil }
            let jobs = items.filter { $0.kind == .scheduled }
            let stack = RailCards.stack(items.filter { $0.kind == .heartbeat }.map(Self.row), spacing: 6)
            if !jobs.isEmpty { stack.children.append(limited(jobs.map(Self.row), .schedules, showsAll: reading.showsAll)) }
            return stack
        }
    }

    private static func row(_ schedule: PersonalAgentSchedule) -> UIElement {
        let title = PersonalAgentDetailWords.title(schedule), timing = PersonalAgentDetailWords.timing(schedule)
        let glyph = schedule.kind == .heartbeat ? "\u{EB51}" : ConversationStyle.Glyph.clock
        let when = timing.map { [RailCards.words($0, color: WindowsTheme.tertiaryText)] } ?? []
        for words in when { words.maxWidth = 120 }
        let stack = RailCards.stack([RailCards.row(glyph, title, trailing: when)], spacing: 1)
        let inset = Thickness(left: RailCards.iconWidth + 8, top: 0, right: 0, bottom: 0)
        let note = PersonalAgentDetailWords.note(schedule), problem = PersonalAgentDetailWords.problem(schedule)
        if let note {
            let words = Self.note(note)
            let line: FrameworkElement = schedule.kind == .heartbeat ? words
                : marked("\u{E718}", words, color: WindowsTheme.secondaryText)
            line.margin = inset
            stack.children.append(line)
        }
        if let problem {
            let words = RailCards.words(problem, color: SidebarStyle.orange)
            WholeWords.wrap(words, lines: 3)
            let line = marked(ConversationStyle.Glyph.warning, words, color: SidebarStyle.orange)
            line.margin = inset
            stack.children.append(line)
        }
        try? AutomationProperties.setName(stack, [title, timing, note, problem].compactMap { $0 }.joined(separator: ", "))
        return stack
    }

    private static func marked(_ glyph: String, _ words: FrameworkElement, color: ThemeColor) -> FrameworkElement {
        let mark = ComposerParts.glyph(glyph, size: 11, color: color)
        mark.margin = Thickness(left: 0, top: 3, right: 0, bottom: 0)
        return ConversationStyle.marked(mark, words, spacing: 4)
    }

    private func computerRows(_ reading: Part<[PersonalAgentComputer]>) -> UIElement? {
        part(reading, empty: L10n.string("No computers")) { items in
            items.isEmpty ? nil : RailCards.stack(items.map { computer in
                let status = PersonalAgentDetailWords.status(computer)
                let line = Self.line(computer.isCloud ? "\u{E753}" : RailCards.Glyph.computer, computer.name, below: status)
                try? AutomationProperties.setName(line, [computer.name, status].compactMap { $0 }.joined(separator: ", "))
                return line
            }, spacing: 4)
        }
    }

    private func rows(of reading: Memory) -> UIElement? {
        guard let showing else { return nil }
        if let editor, editor.isEdited, reading.files.value == nil {
            editor.keep(saving: reading.saving, failures: reading.failures)
            if case let .failed(failure) = reading.files { editor.show(problem: problem(failure)) }
            return editor.view
        }
        return part(reading.files) { files in
            let editor = editor ?? AgentMemoryEditor(center: center, agent: showing)
            self.editor = editor
            editor.show(.init(files: files, saving: reading.saving, failures: reading.failures))
            return editor.view
        }
    }

    private func rows(of reading: Outputs) -> UIElement? {
        ages[2].clear()
        let failedAt = reading.items.firstIndex { $0.id == reading.failed?.id }
        let count = max(reading.count, failedAt.map { $0 + 1 } ?? 0)
        let stack = RailCards.stack()
        for output in reading.items.prefix(count) {
            let line = RailCards.row(Self.glyph(output), output.title, trailing: Self.ago(output.producedAt, ages[2]),
                                     offersWhole: false)
            let origin = PersonalAgentDetailWords.origin(output)
            let button = Self.opening(line, name: output.title, help: "\(output.title)\n\(origin)", status: [origin], isOpened: false) { [weak self] in
                self?.open(output)
            }
            KeptKeyboard.name(button, Self.key(output))
            PressUnderWay.show(reading.isOpening, on: button)
            stack.children.append(button)
            guard let failed = reading.failed, failed.id == output.id else { continue }
            let problem = Self.problem(failed.failure.message, nil, isStacked: true) { [weak self] in self?.open(output) }
            problem.margin = Thickness(left: 0, top: 0, right: 0, bottom: 4)
            stack.children.append(problem)
        }
        if reading.items.count > count {
            let title = L10n.format("Show %lld more", Int64(min(Self.outputStep, reading.items.count - count)))
            let firstNew = Self.key(reading.items[count])
            let more = RailCards.textButton(title) { [weak self] in
                self?.outputs.next = firstNew
                self?.outputCount = count + Self.outputStep
                self?.follow()
            }
            KeptKeyboard.name(more, Self.moreOutputsKey)
            stack.children.append(more)
        }
        if reading.isLooking {
            let line = ConnectorSetupParts.line(spacing: 6, [
                ConversationStyle.spinner(size: 12), Self.note(L10n.string("Looking for outputs…"))
            ])
            line.margin = Thickness(left: 0, top: 4, right: 0, bottom: 0)
            stack.children.append(line)
            if let lookingBy {
                let title = lookingBy == Self.retryOutputsKey ? "Try again" : "Look further back"
                let button = RailCards.textButton(L10n.string(title)) {}
                KeptKeyboard.name(button, lookingBy)
                PressUnderWay.show(true, on: button)
                stack.children.append(button)
            }
            return stack
        }
        lookingBy = nil
        if reading.items.isEmpty { stack.children.append(Self.note(L10n.string("No outputs found yet"))) }
        if let problem = reading.problem {
            stack.children.append(Self.problem(problem, reading.detail, key: Self.retryOutputsKey) { [weak self, center] in
                self?.lookingBy = Self.retryOutputsKey
                center.retryOutputs()
            })
        }
        if reading.hasEarlier {
            let earlier = RailCards.textButton(L10n.string("Look further back")) { [weak self, center] in
                self?.lookingBy = Self.earlierOutputsKey
                center.readEarlierOutputs()
            }
            KeptKeyboard.name(earlier, Self.earlierOutputsKey)
            stack.children.append(earlier)
        }
        return stack
    }

    private static func key(_ output: PersonalAgentOutput) -> String { "output \(output.id)" }

    private static func key(_ item: PersonalAgentActivity) -> String { "activity \(item.id)" }

    private static func glyph(_ output: PersonalAgentOutput) -> String {
        switch output.kind {
        case let .messageFile(file): RailCards.glyph(URL(filePath: file.name.isEmpty ? "file" : file.name))
        case let .remoteFile(file, isImage): isImage ? ConversationStyle.Glyph.picture : RailCards.glyph(URL(filePath: file.name))
        case .link: "\u{E71B}"
        }
    }

    private func open(_ output: PersonalAgentOutput) {
        guard let agent = center.selected, !files.isOpening else { return }
        failed = nil
        let report: @MainActor (AgentFiles.State) -> Void = { [weak self] state in
            guard let self, self.showing == agent.id else { return }
            if case let .failed(failure) = state { self.failed = Failed(id: output.id, failure: failure) }
            self.follow()
        }
        switch output.kind {
        case let .messageFile(file):
            files.open(file.name, isImage: file.isImage, over: view, read: { [center] in
                try await center.download(file, for: agent.id)
            }, report: report)
        case let .remoteFile(file, isImage):
            files.open(file.name, isImage: isImage, over: view, read: { [center] in
                try await center.download(file, for: agent.id)
            }, report: report)
        case let .link(url):
            if PersonalAgentOutputScan.namesItsOwnComputer(url) {
                report(.failed(.remoteAddress))
            } else if !doors.openWeb(url) {
                report(.failed(.unavailable))
            }
        }
        follow()
    }
}

@MainActor
private enum AgentCardFrame {
    static func make(_ content: UIElement, padding: Double) -> Border {
        let frame = Border()
        frame.background = SidebarStyle.clear
        frame.borderBrush = WindowsTheme.separator.brush
        frame.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        frame.cornerRadius = ConversationStyle.corners(8)
        frame.padding = Thickness(left: padding, top: padding, right: padding, bottom: 12)
        (content as? FrameworkElement)?.margin = Thickness(left: -1, top: -1, right: -1, bottom: -1)
        frame.child = content
        return frame
    }
}

@MainActor
private final class AgentCard<Value: Equatable> {
    let view: Border
    var next: String?
    private let slot = Border()
    private let make: @MainActor (Value) -> UIElement?
    private var drawn: Value?
    private var content: UIElement?

    init(_ title: String, make: @escaping @MainActor (Value) -> UIElement?) {
        self.make = make
        let heading = ComposerParts.label(title, size: 12, color: WindowsTheme.text, weight: 600)
        SidebarStyle.least(34, of: heading)
        heading.padding = Thickness(left: 12, top: 9, right: 12, bottom: 0)
        try? AutomationProperties.setHeadingLevel(heading, .level3)
        slot.margin = Thickness(left: 12, top: 0, right: 12, bottom: 0)
        view = AgentCardFrame.make(ConnectorSetupParts.column(spacing: 0, [heading, slot]), padding: 0)
        view.visibility = .collapsed
        KeyboardRest.prepare(view)
    }

    func show(_ value: Value?) {
        guard value != drawn else { return }
        drawn = value
        let next = value.flatMap(make)
        guard next !== content || next == nil else { return }
        defer { self.next = nil }
        let held = KeptKeyboard(in: content)
        content = next
        guard let held else { return put(next) }
        view.holdStill {
            put(next)
            if !givesKeyboard(in: next), !held.returns(to: next) { KeyboardRest.take(in: view) }
        }
    }

    private func put(_ content: UIElement?) {
        slot.child = content
        ConnectorSetupParts.show(view, when: content != nil)
    }

    private func givesKeyboard(in content: UIElement?) -> Bool {
        let row = KeptKeyboard.controls(in: content).first { next != nil && KeptKeyboard.id($0) == next }
        guard let row, row.isEnabled else { return false }
        row.leaveOutQuickPress()
        try? row.updateLayout()
        WindowKeyboard.give(to: row)
        return true
    }
}
