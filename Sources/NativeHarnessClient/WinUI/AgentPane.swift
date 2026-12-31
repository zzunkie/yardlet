import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class AgentPane {
    struct Doors {
        var accounts: @MainActor () -> Void
        var openWeb: @MainActor (URL) -> Bool
        var toggleDetails: @MainActor () -> Void
        var windowHandle: @MainActor () -> UInt64
    }

    private struct Heading: Equatable {
        var agent: PersonalAgent?
        var conversation: ObjectIdentifier?
        var look: AgentAvatar.Look?
        var status: String?
        var motion = PersonalAgentSpriteLayout.Motion.idle
        var isLoading = false
        var failure: PersonalAgentFailure?
        var empty: Empty?
    }

    private enum Empty: Equatable {
        case missing, loading, waiting, nobody
        case failed(PersonalAgentFailure)
    }

    private struct ReplyPlace: Equatable {
        var conversation: ObjectIdentifier?
        var root: String?
    }

    private struct Messages: Equatable {
        enum Older: Equatable { case none, ready, loading, failed(String) }

        struct Answer: Equatable {
            var words: String
            var pending: String?
            var isSending: Bool
            var showsQuestion: Bool
        }

        var rows: [AgentMessage] = []
        var older = Older.none
        var firstID: String?
        var isLoading = false
        var hasLoaded = false
        var answer: Answer?
    }

    @MainActor
    private final class Opening {
        var open: @MainActor (PersonalAgentAttachment) -> Void = { _ in }
        var openWeb: @MainActor (URL) -> Bool = { _ in false }
    }

    let view = Grid()
    let toolbar: Grid
    var isCovered = false {
        didSet { if isCovered != oldValue { fitRest() } }
    }
    private let agents: PersonalAgentsWindowState
    private let files: AgentFiles
    private let doors: Doors
    private let log: QAEventLog
    private let avatar = AgentAvatar(size: 24, plays: true)
    private let name = ComposerParts.label("", size: 13, color: WindowsTheme.text, weight: 600)
    private let status = ComposerParts.label("", size: ConversationStyle.captionSize, weight: 400)
    private let person = Grid()
    private let web: Button
    private let refresh: Button
    private let details = AgentParts.detailsButton()
    private let content = Grid()
    private let failure = Border()
    private var webFailed = false
    private let stack = StackPanel()
    private let history: EndFollowingScroll
    private let list: AgentMessageList
    private let replies: AgentReplyPanel
    private let older = StackPanel()
    private let quiet = Border()
    private let fileNotice = Border()
    private let answer = Border()
    private let placeholder = Border()
    private let composer: AgentComposer
    private var showing: PersonalAgentIdentity?
    private var isShown = false
    private var isHidden = false
    private var isAway = false
    private var heading: Heading?
    private var messages: Messages?
    private var headingReads = 0
    private var messageReads = 0
    private var replyPlace = ReplyPlace()
    private var focusReads = 0
    private var lastFocused: UIElement?
    private var focusBeforeReplies: UIElement?
    private var returnsFocus = true
    private var places = AgentReadingPlaces()
    private var returning: AgentReadingPlaces.Place?
    private var isBackInPlace = false
    private var lastSpot: (id: String, spot: HeldSpot)?

    private var center: PersonalAgentCenter { agents.center }

    init(_ agents: PersonalAgentsWindowState, files: AgentFiles, doors: Doors, log: QAEventLog) {
        self.agents = agents
        self.files = files
        self.doors = doors
        self.log = log
        web = AgentParts.headerButton(MailParts.Glyph.outside, name: L10n.string("Open This Dot on the Web"))
        refresh = AgentParts.headerButton(ComposerParts.Glyph.retry, name: L10n.string("Refresh conversation"))
        composer = AgentComposer(center: agents.center, windowHandle: doors.windowHandle, log: log)
        history = EndFollowingScroll(stack, widest: WindowsTheme.contentWidth)
        toolbar = AgentParts.heading(person, [web, refresh, details])
        let opening = Opening()
        let rows = AgentMessageList.Doors(open: { opening.open($0) }, openWeb: { opening.openWeb($0) })
        list = AgentMessageList(agents.center, doors: rows)
        replies = AgentReplyPanel(agents.center, doors: rows, log: log)
        opening.open = { [weak self] in self?.open($0) }
        opening.openWeb = { [weak self] in self?.openWeb($0) == true }
        layOut()
    }

    func show(_ identity: PersonalAgentIdentity) {
        let isNew = identity != showing, isBack = !isNew && !isShown
        if isNew || isBack {
            if isShown { keepPlace() }
            isBackInPlace = isBack && (returning == nil || isBackInPlace)
            returning = places.come(to: identity, isUnread: center.watch?.unread[identity] != nil)
        }
        showing = identity
        isShown = true
        syncVisibility()
        if isNew { openAtEnd() }
        if isBack, returning == nil { history.showEnd() }
        fitRest()
        followHeading()
        composer.follow()
        followMessages()
        followReplies()
        replies.follow()
        Task { [weak self, agents] in
            await agents.show(identity)
            self?.syncVisibility()
            self?.endReturn(to: identity)
        }
    }

    private func keepPlace() {
        guard let showing else { return }
        if let returning, !isBackInPlace { return places.leave(showing, at: returning) }
        guard let messages, !history.isFollowing, let (id, spot) = history.spot(among: list.elements) ?? lastSpot else {
            return places.leave(showing, at: nil)
        }
        places.leave(showing, at: .init(messageID: id, into: spot.into, height: spot.height, newest: .init(of: messages.rows)))
    }

    private func endReturn(to identity: PersonalAgentIdentity) {
        guard isShown, showing == identity, returning != nil, center.conversation?.isLoading == false else { return }
        followMessages()
        if isBackInPlace { returning = nil }
    }

    private func goBackToPlace() {
        guard let returning, !isBackInPlace,
              let element = list.elements.first(where: { $0.id == returning.messageID })?.element else { return }
        let spot = HeldSpot(element: element, height: returning.height, into: returning.into)
        isBackInPlace = history.show(spot)
        if isBackInPlace { lastSpot = (returning.messageID, spot) }
    }

    func hide() {
        guard isShown else { return }
        keepPlace()
        isShown = false
        headingReads += 1
        messageReads += 1
        focusReads += 1
        replies.stop()
        composer.stop()
        fitRest()
        stopOpening()
        syncVisibility()
    }

    func windowHidden(_ isHidden: Bool, isAway: Bool) {
        self.isHidden = isHidden
        self.isAway = isAway
        fitRest()
        syncVisibility()
    }

    private func syncVisibility() {
        let visible = isShown && !isHidden && showing != nil
            && center.selectedID == showing && center.conversation != nil
        center.setVisible(visible)
    }

    func showDetails(isOn: Bool) { AgentParts.mark(details, isOn: isOn) }

    private func fitRest() {
        let rests = isHidden || isAway || !isShown || isCovered
        avatar.isPaused = rests
        list.isPaused = rests
        replies.isPaused = rests
    }

    private func stopOpening() {
        files.stop()
        showFileNotice(.opened)
    }

    func focus() { composer.focus() }

    func emphasize(_ emphasis: ComposerCard.Emphasis) { composer.emphasize(emphasis) }

    var headingButtons: [FrameworkElement] { [web, refresh, details] }

    private func layOut() {
        view.background = ComposerParts.clear
        let words = StackPanel()
        words.verticalAlignment = .center
        words.children.append(name)
        words.children.append(status)
        avatar.view.verticalAlignment = .center
        avatar.view.margin = Thickness(left: 0, top: 0, right: 8, bottom: 0)
        SidebarStyle.columns(person, [SidebarStyle.auto, SidebarStyle.star])
        try? Grid.setColumn(words, 1)
        for part in [avatar.view, words] as [UIElement] { person.children.append(part) }
        web.click.addHandler { [weak self] _, _ in self?.openWeb() }
        refresh.click.addHandler { [weak self] _, _ in
            if let self, !PressUnderWay.isUnderWay(self.refresh) { self.reload() }
        }
        details.click.addHandler { [weak self] _, _ in self?.doors.toggleDetails() }

        MailParts.rows(content, [
            SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.auto
        ])
        view.children.append(content)
        placeholder.verticalAlignment = .stretch
        KeyboardRest.prepare(placeholder)
        view.children.append(placeholder)

        WindowsTheme.conversationColumn(failure, top: 8, bottom: 8)
        content.children.append(failure)
        stack.horizontalAlignment = .center
        stack.padding = Thickness(left: WindowsTheme.conversationInset, top: 16, right: WindowsTheme.conversationInset,
                                  bottom: ConversationStyle.bottomPadding)
        KeyboardRest.prepare(stack)
        older.orientation = .horizontal
        older.spacing = 8
        older.minHeight = 28
        older.horizontalAlignment = .center
        older.margin = Thickness(left: 0, top: 0, right: 0, bottom: ConversationStyle.turnSpacing)
        stack.children.append(older)
        stack.children.append(list.view)
        quiet.padding = Thickness(left: 0, top: 30, right: 0, bottom: 30)
        stack.children.append(quiet)
        try? Grid.setRow(history.view, 1)
        content.children.append(history.view)
        history.earliest = { [weak self] in
            guard let messages = self?.messages, messages.older == .ready else { return nil }
            return messages.firstID
        }
        history.loadEarlier = { [weak self] in self?.readEarlier() }
        history.readerMoved = { [weak self] in
            guard let self else { return }
            self.returning = nil
            self.lastSpot = self.history.spot(among: self.list.elements) ?? self.lastSpot
        }

        WindowsTheme.conversationColumn(fileNotice, bottom: 4)
        try? Grid.setRow(fileNotice, 2)
        content.children.append(fileNotice)
        WindowsTheme.conversationColumn(answer, top: 6)
        try? Grid.setRow(answer, 3)
        content.children.append(answer)
        layOutReplies()
        try? Grid.setRow(composer.view, 4)
        content.children.append(composer.view)
        for element in [failure, fileNotice, answer, placeholder, content] as [UIElement] {
            ConnectorSetupParts.show(element, when: false)
        }
    }

    private func layOutReplies() {
        WindowsTheme.conversationColumn(replies.view, inset: -AgentReplyPanel.inset, top: 8, bottom: AgentReplyPanel.roomBelow)
        try? Grid.setRowSpan(replies.view, 5)
        content.children.append(replies.view)
        for part in [content, composer.view] as [FrameworkElement] {
            part.sizeChanged.addHandler { [weak self] _, _ in
                guard let self else { return }
                self.replies.fit(in: self.content.actualHeight, around: self.composer.view.actualHeight)
            }
        }
        view.pointerPressed.addHandler { [weak self] _, args in self?.pressed(args) }
        history.view.gotFocus.addHandler { [weak self] _, args in
            guard let self, let element = args?.originalSource as? UIElement else { return }
            self.lastFocused = element
            if element.focusState == .pointer { self.closeRepliesFromOutside() }
        }
        composer.view.gotFocus.addHandler { [weak self] _, _ in self?.lastFocused = nil }
        content.keyDown.addHandler { [weak self] _, args in
            guard let self, let args, args.key == .escape, !args.handled, self.replies.isOpen else { return }
            args.handled = true
            self.center.closeReplies()
        }
    }

    private func pressed(_ args: PointerRoutedEventArgs?) {
        guard replies.isOpen, let args else { return }
        let isInside = [replies.view, composer.view].contains { (element: FrameworkElement) in
            guard let place = (try? args.getCurrentPoint(element))?.position else { return false }
            return (0...element.actualWidth).contains(Double(place.x)) && (0...element.actualHeight).contains(Double(place.y))
        }
        if !isInside { closeRepliesFromOutside() }
    }

    private func closeRepliesFromOutside() {
        guard replies.isOpen else { return }
        returnsFocus = false
        center.closeReplies()
    }

    private func followReplies() {
        focusReads += 1
        let current = focusReads
        let next = withObservationTracking {
            ReplyPlace(conversation: center.conversation.map(ObjectIdentifier.init),
                       root: center.conversation?.replies.focus?.rootID)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, current == self.focusReads else { return }
                self.followReplies()
            }
        }
        let old = replyPlace
        replyPlace = next
        guard next.root != old.root else { return }
        if next.root != nil {
            if old.root == nil { focusBeforeReplies = lastFocused }
            giveKeyboard(to: nil)
        } else {
            if returnsFocus, next.conversation == old.conversation {
                giveKeyboard(to: focusBeforeReplies)
            }
            focusBeforeReplies = nil
            returnsFocus = true
        }
    }

    private func giveKeyboard(to part: UIElement?) {
        guard !WindowKeyboard.waits(for: view, { [weak self] in self?.giveKeyboard(to: part) }) else { return }
        if let part { _ = try? part.focus(.programmatic) } else { composer.focus() }
    }

    private func ask(_ question: PersonalAgentConfirmation, then confirm: @escaping @MainActor () -> Void) {
        list.ask(question, then: confirm)
    }

    private func drawAnswer(_ next: Messages.Answer?) {
        let held = KeptKeyboard(in: answer)
        answer.child = next == nil ? nil : center.conversation.map { conversation in
            AgentOptionStatus.view(conversation.optionReply, showsQuestion: conversation.showsWaitingQuestion) { [weak self] in
                self?.ask($0, then: $1)
            }
        }
        ConnectorSetupParts.show(answer, when: answer.child != nil)
        if let held, !held.returns(to: answer) { giveKeyboard(to: nil) }
    }

    private func openAtEnd() {
        history.reset()
        lastSpot = nil
        messages = nil
        list.show([])
        drawAnswer(nil)
        stopOpening()
    }

    private func followHeading() {
        headingReads += 1
        let current = headingReads
        let next = withObservationTracking { readHeading() } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, current == self.headingReads else { return }
                self.followHeading()
            }
        }
        draw(next)
        syncVisibility()
    }

    private func readHeading() -> Heading {
        guard let showing else { return Heading(empty: .nobody) }
        guard let agent = center.selected, agent.id == showing, let conversation = center.conversation else {
            return Heading(empty: readEmpty(showing))
        }
        let status = center.isReconnecting ? L10n.string("Reconnecting") : center.status(for: agent).label
        return Heading(agent: agent, conversation: ObjectIdentifier(conversation), look: .init(agent, in: center),
                       status: status, motion: center.motion(for: agent),
                       isLoading: conversation.isLoading,
                       failure: conversation.failure ?? center.providerFailures[agent.provider] ?? center.failure)
    }

    private func readEmpty(_ showing: PersonalAgentIdentity) -> Empty {
        let failure = center.providerFailures[showing.provider] ?? center.failure
        if center.hasLoaded, !center.isLoading, failure == nil, !center.agents.contains(where: { $0.id == showing }) {
            return center.agents.isEmpty ? .nobody : .missing
        }
        if center.isLoading || (!center.hasLoaded && failure == nil) { return .loading }
        return failure.map { .failed($0) } ?? .waiting
    }

    private func draw(_ next: Heading) {
        guard next != heading else { return }
        let old = heading
        heading = next
        let title = next.agent?.name ?? showing.map(agents.name(of:)) ?? L10n.string("Personal agents")
        name.text = title
        status.text = next.status ?? ""
        ConnectorSetupParts.show(status, when: next.status != nil)
        ConnectorSetupParts.show(avatar.view, when: next.look != nil)
        if let look = next.look { avatar.show(look, motion: next.motion) }
        let page = next.agent.flatMap { $0.capabilities.contains(.originalApp) ? DotsLinks.web(for: $0) : nil }
        ConnectorSetupParts.show(web, when: page != nil)
        PressUnderWay.show(next.isLoading, on: refresh)
        for button in [refresh, details] { ConnectorSetupParts.show(button, when: next.agent != nil) }
        ConnectorSetupParts.show(content, when: next.agent != nil)
        ConnectorSetupParts.show(placeholder, when: next.agent == nil)
        if old?.failure != next.failure {
            let held = KeptKeyboard(in: failure)
            failure.child = next.failure.map { failure in
                AgentParts.notice(failure.message, buttons: [
                    ConversationStyle.grayButton(L10n.string("Try again")) { [weak self] in self?.reload() }
                ])
            }
            ConnectorSetupParts.show(failure, when: next.failure != nil)
            if let held, !held.returns(to: failure) { giveKeyboard(to: nil) }
        }
        let held = KeptKeyboard(in: placeholder), wasInPlaceholder = held != nil || KeyboardRest.has(placeholder)
        if next.agent == nil { drawPlaceholder(title, next.empty ?? .waiting) } else { placeholder.child = nil }
        goBackToPlace()
        if old?.agent != next.agent || old?.conversation != next.conversation {
            composer.show(next.agent, next.agent == nil ? nil : center.conversation)
            if let agent = next.agent, old?.agent?.id != agent.id { log.write("agent: \(QAEventLog.masked(agent.name))") }
        }
        if wasInPlaceholder {
            if next.agent != nil {
                giveKeyboard(to: nil)
            } else if held?.returns(to: placeholder) != true {
                KeyboardRest.take(in: placeholder)
            }
        }
        if old?.look != next.look, old != nil { followMessages() }
    }

    private func drawPlaceholder(_ title: String, _ empty: Empty) {
        func place(_ detail: String, _ action: Button? = nil, isLoading: Bool = false) {
            placeholder.child = MailParts.emptyPage(glyph: "\u{E99A}", title: title, detail: detail, action: action,
                                                    isLoading: isLoading, markSize: 38, titleSize: 17, spacing: 14)
        }
        switch empty {
        case .loading, .waiting:
            place(L10n.string("Loading personal agents…"), isLoading: true)
        case .missing:
            place(L10n.string("This personal agent is not in the chosen account."),
                  AgentParts.remedy(for: .signInRequired, isFramed: true, accounts: doors.accounts, retry: {}))
        case .nobody:
            place(L10n.string("Create your dot in ChatGPT, then refresh here."),
                  ConversationStyle.grayButton(L10n.string("Refresh")) { [weak self] in self?.agents.reconnect() })
        case let .failed(failure):
            place(failure.message, AgentParts.remedy(for: failure, isFramed: true, accounts: doors.accounts) { [weak self] in
                self?.agents.reconnect()
            })
        }
    }

    private func followMessages() {
        messageReads += 1
        let current = messageReads
        let next = withObservationTracking { readMessages() } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, current == self.messageReads else { return }
                self.followMessages()
            }
        }
        if let next { draw(next) }
    }

    private func readMessages() -> Messages? {
        guard let agent = center.selected, agent.id == showing, let conversation = center.conversation else { return nil }
        let messages = conversation.visibleMessages
        var next = Messages(rows: list.read(messages, in: conversation, from: agent), firstID: messages.first?.id,
                            isLoading: conversation.isLoading, hasLoaded: conversation.loaded)
        if conversation.showsOptionStatus {
            let reply = conversation.optionReply
            next.answer = .init(words: reply.waitingWords, pending: reply.pending?.requestID, isSending: reply.isSending,
                                showsQuestion: conversation.showsWaitingQuestion)
        }
        if conversation.before != nil || conversation.olderFailure != nil {
            next.older = conversation.isLoading && conversation.loaded ? .loading
                : conversation.olderFailure.map { .failed($0.message) } ?? .ready
        }
        return next
    }

    private func draw(_ next: Messages) {
        guard next != messages else { return }
        let old = messages
        messages = next
        let ids = next.rows.map(\.message.id), oldIDs = old?.rows.map(\.message.id) ?? []
        if let returning, !ids.isEmpty {
            let holds = returning.holds(among: ids, newest: .init(of: next.rows))
            if !holds { self.returning = nil }
            if !holds || !isBackInPlace { history.isFollowing = !holds }
        } else if let last = next.rows.last?.message, last.author == .person, last.id != oldIDs.last {
            history.isFollowing = true
        }
        history.change(from: oldIDs, to: ids) {
            if old?.older != next.older { drawOlder(next.older) }
            list.show(next.rows)
            if old?.answer != next.answer { drawAnswer(next.answer) }
            if old?.rows.isEmpty != next.rows.isEmpty || old?.isLoading != next.isLoading || old?.hasLoaded != next.hasLoaded {
                drawQuiet(next)
            }
        }
        goBackToPlace()
        if oldIDs != ids { log.write("agent messages: \(ids.count)") }
    }

    private func drawQuiet(_ next: Messages) {
        if !next.rows.isEmpty {
            quiet.child = nil
        } else if next.hasLoaded {
            let words = ConversationStyle.prose(L10n.string("No messages yet"), size: ConversationStyle.calloutSize, tone: .secondary,
                                                selectable: false)
            words.horizontalAlignment = .center
            quiet.child = words
        } else if next.isLoading {
            let ring = ConversationStyle.spinner(size: 16)
            ring.horizontalAlignment = .center
            quiet.child = ring
        } else {
            quiet.child = nil
        }
        ConnectorSetupParts.show(quiet, when: quiet.child != nil)
    }

    private func drawOlder(_ state: Messages.Older) {
        let held = KeptKeyboard(in: older)
        older.children.clear()
        ConnectorSetupParts.show(older, when: state != .none)
        defer {
            if let held { older.holdStill { if !held.returns(to: older) { KeyboardRest.take(in: stack) } } }
        }
        func words(_ text: String) -> TextBlock {
            ComposerParts.label(text, size: ConversationStyle.captionSize, weight: 400)
        }
        func read(_ title: String) -> Button {
            let button = SidePanelParts.segment(L10n.string(title), isOn: false) { [weak self] in self?.readEarlier() }
            KeptKeyboard.name(button, "earlier messages")
            PressUnderWay.show(state == .loading, on: button)
            return button
        }
        switch state {
        case .none: return
        case .ready: older.children.append(read("Load earlier messages"))
        case .loading:
            older.children.append(ConversationStyle.spinner(size: 12))
            older.children.append(held == nil ? words(L10n.string("Loading earlier messages…")) : read("Load earlier messages"))
        case let .failed(detail):
            let note = words(L10n.string("Earlier messages could not be loaded."))
            HoverHint.show(detail, on: note)
            older.children.append(note)
            older.children.append(read("Try again"))
        }
    }

    private func readEarlier() {
        guard center.conversation?.isLoading == false else { return }
        history.isFollowing = false
        Task { [center] in await center.refreshConversation(older: true) }
    }

    private func reload() {
        guard let agent = center.selected else { return agents.reconnect() }
        if (center.failure ?? center.providerFailures[agent.provider]) != nil { return agents.reconnect() }
        Task { [center] in await center.refreshConversation(rereads: true) }
        center.refreshDetails()
    }

    private func openWeb() {
        guard let agent = center.selected, let page = DotsLinks.web(for: agent) else { return }
        _ = openWeb(page)
    }

    private func openWeb(_ url: URL) -> Bool {
        let isOpen = doors.openWeb(url)
        guard center.selected.flatMap({ DotsLinks.web(for: $0) }) == url, isOpen == webFailed else { return isOpen }
        webFailed = !isOpen
        fileNotice.child = isOpen ? nil : AgentParts.notice(L10n.string("Dots could not be opened."))
        ConnectorSetupParts.show(fileNotice, when: !isOpen)
        return isOpen
    }

    private func open(_ attachment: PersonalAgentAttachment) {
        guard let agent = center.selected else { return }
        files.open(attachment.name, isImage: attachment.isImage, over: view, read: { [center] in
            try await center.download(attachment, for: agent.id)
        }, report: { [weak self] in self?.showFileNotice($0) })
    }

    private func showFileNotice(_ state: AgentFiles.State) {
        webFailed = false
        switch state {
        case .opened: fileNotice.child = nil
        case .reading:
            let ring = ConversationStyle.spinner(size: 14)
            ring.horizontalAlignment = .center
            fileNotice.child = ring
        case let .failed(failure): fileNotice.child = AgentParts.notice(failure.message)
        }
        ConnectorSetupParts.show(fileNotice, when: fileNotice.child != nil)
    }
}
