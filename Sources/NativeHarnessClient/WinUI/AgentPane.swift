import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class AgentPane {
    struct Doors {
        var accounts: @MainActor () -> Void
        var openWeb: @MainActor (URL) -> Void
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

    let view = Grid()
    private let agents: PersonalAgentsWindowState
    private let doors: Doors
    private let log: QAEventLog
    private let avatar = AgentAvatar(size: 24, plays: true)
    private let name = ComposerParts.label("", size: 13, color: WindowsTheme.text, weight: 600)
    private let status = ComposerParts.label("", size: ConversationStyle.captionSize, weight: 400)
    private let web: Button
    private let refresh: Button
    private let content = Grid()
    private let failure = Border()
    private let history = ScrollViewer()
    private let stack = StackPanel()
    private let older = StackPanel()
    private let quiet = Border()
    private let fileNotice = Border()
    private let answer = Border()
    private let placeholder = Border()
    private let composer: AgentComposer
    private var rows: KeyedRows<AgentMessage>?
    private var requests: [String: AgentRequestCard] = [:]
    private var questions: [String: AgentOptionQuestion] = [:]
    private var showing: PersonalAgentIdentity?
    private var isShown = false
    private var isHidden = false
    private var heading: Heading?
    private var messages: Messages?
    private var headingReads = 0
    private var messageReads = 0
    private var staysAtEnd = true
    private var scrollsItself = false
    private var lastSeen: (offset: Double, height: Double, viewport: Double)?
    private var topLoading = TranscriptTopLoading()
    private var opening: Task<Void, Never>?
    private var openings = 0

    private var center: PersonalAgentCenter { agents.center }

    init(_ agents: PersonalAgentsWindowState, doors: Doors, log: QAEventLog) {
        self.agents = agents
        self.doors = doors
        self.log = log
        web = MailParts.iconButton(MailParts.Glyph.outside, name: L10n.string("Open This Dot on the Web")) {}
        refresh = MailParts.iconButton(ComposerParts.Glyph.retry, name: L10n.string("Refresh conversation")) {}
        composer = AgentComposer(center: agents.center, windowHandle: doors.windowHandle, log: log)
        layOut()
    }

    func show(_ identity: PersonalAgentIdentity) {
        let isNew = identity != showing
        showing = identity
        isShown = true
        center.setVisible(!isHidden)
        if isNew { openAtEnd() }
        followHeading()
        followMessages()
        Task { [agents] in await agents.show(identity) }
    }

    func hide() {
        guard isShown else { return }
        isShown = false
        headingReads += 1
        messageReads += 1
        avatar.isPaused = true
        stopOpening()
        center.setVisible(false)
    }

    func windowHidden(_ isHidden: Bool) {
        self.isHidden = isHidden
        avatar.isPaused = isHidden || !isShown
        if isShown { center.setVisible(!isHidden) }
    }

    func focus() { composer.focus() }

    private func layOut() {
        view.background = WindowsTheme.canvas.brush
        MailParts.rows(view, [SidebarStyle.auto, SidebarStyle.star])
        let words = StackPanel()
        words.verticalAlignment = .center
        words.children.append(name)
        words.children.append(status)
        avatar.view.verticalAlignment = .center
        view.children.append(MailParts.toolbar(ConnectorSetupParts.line(spacing: 8, [avatar.view, words]), [web, refresh]))
        web.click.addHandler { [weak self] _, _ in self?.openWeb() }
        refresh.click.addHandler { [weak self] _, _ in self?.reload() }

        MailParts.rows(content, [
            SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.auto
        ])
        try? Grid.setRow(content, 1)
        view.children.append(content)
        placeholder.verticalAlignment = .stretch
        try? Grid.setRow(placeholder, 1)
        view.children.append(placeholder)

        WindowsTheme.conversationColumn(failure, top: 8, bottom: 8)
        content.children.append(failure)
        history.horizontalScrollBarVisibility = .disabled
        stack.horizontalAlignment = .center
        stack.padding = Thickness(left: WindowsTheme.conversationInset, top: 16, right: WindowsTheme.conversationInset,
                                  bottom: ConversationStyle.bottomPadding)
        older.orientation = .horizontal
        older.spacing = 8
        older.height = 28
        older.horizontalAlignment = .center
        older.margin = Thickness(left: 0, top: 0, right: 0, bottom: ConversationStyle.turnSpacing)
        stack.children.append(older)
        let rows = KeyedRows<AgentMessage>(spacing: 0) { [weak self] entry in
            guard let self else { return Border() }
            return AgentMessageRow(entry.row, doors: self.rowDoors).element()
        }
        self.rows = rows
        stack.children.append(rows.view)
        quiet.padding = Thickness(left: 0, top: 30, right: 0, bottom: 30)
        stack.children.append(quiet)
        history.content = stack
        try? Grid.setRow(history, 1)
        content.children.append(history)
        history.sizeChanged.addHandler { [weak self] _, _ in
            guard let self else { return }
            self.stack.width = min(WindowsTheme.contentWidth, max(0, self.history.actualWidth))
            if self.staysAtEnd { self.scrollToEnd() }
        }
        stack.sizeChanged.addHandler { [weak self] _, _ in
            if self?.staysAtEnd == true { self?.scrollToEnd() }
        }
        history.viewChanged.addHandler { [weak self] _, args in self?.scrolled(isMoving: args?.isIntermediate == true) }
        stack.pointerWheelChanged.addHandler { [weak self] _, _ in self?.topLoading.readerBeganScrolling() }

        WindowsTheme.conversationColumn(fileNotice, bottom: 4)
        try? Grid.setRow(fileNotice, 2)
        content.children.append(fileNotice)
        WindowsTheme.conversationColumn(answer, top: 6)
        try? Grid.setRow(answer, 3)
        content.children.append(answer)
        try? Grid.setRow(composer.view, 4)
        content.children.append(composer.view)
        for element in [failure, fileNotice, answer, placeholder, content] as [UIElement] {
            ConnectorSetupParts.show(element, when: false)
        }
    }

    private var rowDoors: AgentMessageRow.Doors {
        AgentMessageRow.Doors(
            look: { [weak self] in self?.heading?.look },
            open: { [weak self] in self?.open($0) },
            openWeb: { [doors] in doors.openWeb($0) },
            picture: { [weak self] picture in
                guard let self, let showing = self.showing else { return nil }
                return await AgentPictures.of(self.center).picture(picture, for: showing, in: self.center)
            },
            retryPicture: { [weak self] picture in
                guard let self, let showing = self.showing else { return }
                AgentPictures.of(self.center).retry(picture, for: showing)
            },
            asks: { [weak self] in self?.asks($0, in: $1) ?? [] })
    }

    private func asks(_ row: AgentMessage, in panel: StackPanel) -> [FrameworkElement] {
        guard let conversation = center.conversation else { return [] }
        let id = row.message.id
        var views: [FrameworkElement] = []
        if row.request != nil, let item = conversation.requests[id] {
            if requests[id]?.item !== item {
                requests[id]?.close()
                let page = row.agent.capabilities.contains(.originalApp) ? DotsLinks.web(for: row.agent) : nil
                requests[id] = AgentRequestCard(item, page: page, doors: .init(
                    respond: { [center] item, result in Task { await center.respond(to: item, with: result) } },
                    check: { [center] item in Task { await center.checkInputRequest(item) } },
                    openLink: { [doors] in doors.openWeb($0) }))
            }
            if let card = requests[id] { views.append(card.claimed(by: panel)) }
        }
        if let option = row.option {
            if let kept = questions[id], kept.reply === conversation.optionReply {
                kept.show(option)
            } else {
                questions[id]?.close()
                questions[id] = AgentOptionQuestion(option, messageID: id, reply: conversation.optionReply, doors: .init(
                    choose: { [center] id, index in Task { await center.chooseOption(index, in: id) } },
                    retry: { [center] in Task { await center.retryOptionReply() } },
                    ask: { [weak self] in self?.ask($0, then: $1) }))
            }
            if let question = questions[id] {
                let view = question.claimed(by: panel)
                view.horizontalAlignment = .left
                views.append(view)
            }
        }
        return views
    }

    private func ask(_ question: PersonalAgentConfirmation, then confirm: @escaping @MainActor () -> Void) {
        AgentParts.confirm(question.title, question.message, action: question.action, over: view, then: confirm)
    }

    private func forgetAsks(besides rows: [AgentMessage]) {
        let asking = Set(rows.filter { $0.request != nil }.map(\.message.id))
        let choosing = Set(rows.filter { $0.option != nil }.map(\.message.id))
        for (id, card) in requests where !asking.contains(id) {
            card.close()
            requests[id] = nil
        }
        for (id, question) in questions where !choosing.contains(id) {
            question.close()
            questions[id] = nil
        }
    }

    private func drawAnswer(_ next: Messages.Answer?) {
        answer.child = next == nil ? nil : center.conversation.map { conversation in
            AgentOptionStatus.view(conversation.optionReply, showsQuestion: conversation.showsWaitingQuestion) { [weak self] in
                self?.ask($0, then: $1)
            }
        }
        ConnectorSetupParts.show(answer, when: answer.child != nil)
    }

    private func openAtEnd() {
        staysAtEnd = true
        topLoading = TranscriptTopLoading()
        lastSeen = nil
        messages = nil
        rows?.show([])
        forgetAsks(besides: [])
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
        avatar.isPaused = isHidden || !isShown
        if let look = next.look { avatar.show(look, motion: next.motion) }
        let page = next.agent.flatMap { $0.capabilities.contains(.originalApp) ? DotsLinks.web(for: $0) : nil }
        ConnectorSetupParts.show(web, when: page != nil)
        ConnectorSetupParts.show(refresh, when: next.agent != nil)
        refresh.isEnabled = !next.isLoading
        ConnectorSetupParts.show(content, when: next.agent != nil)
        ConnectorSetupParts.show(placeholder, when: next.agent == nil)
        if old?.failure != next.failure {
            failure.child = next.failure.map { failure in
                AgentParts.notice(failure.message, buttons: [
                    SidePanelParts.segment(L10n.string("Try again"), isOn: false) { [weak self] in self?.reload() }
                ])
            }
            ConnectorSetupParts.show(failure, when: next.failure != nil)
        }
        if next.agent == nil { drawPlaceholder(title, next.empty ?? .waiting) } else { placeholder.child = nil }
        if old?.agent != next.agent || old?.conversation != next.conversation {
            composer.show(next.agent, next.agent == nil ? nil : center.conversation)
            if let agent = next.agent, old?.agent?.id != agent.id { log.write("agent: \(agent.name)") }
        }
        if old?.look != next.look, old != nil { followMessages() }
    }

    private func drawPlaceholder(_ title: String, _ empty: Empty) {
        let glyph = "\u{E99A}"
        switch empty {
        case .loading, .waiting:
            placeholder.child = SidePanelParts.loading(L10n.string("Loading personal agents…"))
        case .missing:
            let open = AgentParts.remedy(for: .signInRequired, accounts: doors.accounts, retry: {})
            placeholder.child = MailParts.placeholder(
                glyph: glyph, title: title, detail: L10n.string("This personal agent is not in the chosen account."), action: open)
        case .nobody:
            placeholder.child = MailParts.placeholder(
                glyph: glyph, title: title, detail: L10n.string("Create your dot in ChatGPT, then refresh here."),
                action: SidePanelParts.segment(L10n.string("Refresh"), isOn: false) { [weak self] in self?.agents.reconnect() })
        case let .failed(failure):
            let remedy = AgentParts.remedy(for: failure, accounts: doors.accounts) { [weak self] in self?.agents.reconnect() }
            placeholder.child = MailParts.placeholder(glyph: glyph, title: title, detail: failure.message, action: remedy)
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
        var next = Messages(rows: AgentMessage.rows(of: messages, from: agent,
                                                    look: AgentAvatar.Look(agent, in: center).version),
                            firstID: messages.first?.id, isLoading: conversation.isLoading, hasLoaded: conversation.loaded)
        for index in next.rows.indices where next.rows[index].message.author == .agent && !next.rows[index].message.isDeleted {
            let message = next.rows[index].message
            next.rows[index].request = conversation.requests[message.id].map(ObjectIdentifier.init)
            next.rows[index].option = conversation.optionState(of: message)
        }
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
        let belowTop = history.scrollableHeight - history.verticalOffset
        let ids = next.rows.map(\.message.id), oldIDs = old?.rows.map(\.message.id) ?? []
        if let last = next.rows.last?.message, last.author == .person, last.id != oldIDs.last { staysAtEnd = true }
        if old?.older != next.older { drawOlder(next.older) }
        rows?.show(next.rows.map { .init(id: $0.message.id, row: $0) })
        forgetAsks(besides: next.rows)
        if old?.answer != next.answer { drawAnswer(next.answer) }
        if old?.rows.isEmpty != next.rows.isEmpty || old?.isLoading != next.isLoading || old?.hasLoaded != next.hasLoaded {
            drawQuiet(next)
        }
        if staysAtEnd {
            try? view.updateLayout()
            scrollToEnd()
        } else if TranscriptTopLoading.earlierItemsArrived(from: oldIDs, to: ids) {
            try? view.updateLayout()
            scroll(to: max(0, history.scrollableHeight - belowTop))
        }
        if oldIDs != ids { log.write("agent messages: \(ids.count)") }
    }

    private func drawQuiet(_ next: Messages) {
        if !next.rows.isEmpty {
            quiet.child = nil
        } else if next.hasLoaded {
            let words = ConversationStyle.text(L10n.string("No messages yet"), size: ConversationStyle.calloutSize, tone: .secondary,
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
        older.children.clear()
        ConnectorSetupParts.show(older, when: state != .none)
        func words(_ text: String) -> TextBlock {
            ComposerParts.label(text, size: ConversationStyle.captionSize, weight: 400)
        }
        func read(_ title: String) -> Button {
            SidePanelParts.segment(L10n.string(title), isOn: false) { [weak self] in self?.readEarlier() }
        }
        switch state {
        case .none: return
        case .ready: older.children.append(read("Load earlier messages"))
        case .loading:
            older.children.append(ConversationStyle.spinner(size: 12))
            older.children.append(words(L10n.string("Loading earlier messages…")))
        case let .failed(detail):
            let note = words(L10n.string("Earlier messages could not be loaded."))
            try? ToolTipService.setToolTip(note, detail)
            older.children.append(note)
            older.children.append(read("Try again"))
        }
    }

    private func readEarlier() {
        guard center.conversation?.isLoading == false else { return }
        staysAtEnd = false
        Task { [center] in await center.refreshConversation(older: true) }
    }

    private func reload() {
        guard let agent = center.selected else { return agents.reconnect() }
        if (center.failure ?? center.providerFailures[agent.provider]) != nil { return agents.reconnect() }
        Task { [center] in await center.refreshConversation() }
        center.refreshDetails()
    }

    private func openWeb() {
        guard let agent = center.selected, let page = DotsLinks.web(for: agent) else { return }
        doors.openWeb(page)
    }

    private var isAtEnd: Bool { history.verticalOffset >= history.scrollableHeight - 48 }

    private func scrollToEnd() { scroll(to: history.scrollableHeight) }

    private func scroll(to offset: Double) {
        let target = min(offset, history.scrollableHeight)
        guard abs(target - history.verticalOffset) > 0.5 else { return }
        scrollsItself = true
        if (try? history.changeView(nil, target, nil, true)) != true { scrollsItself = false }
    }

    private func scrolled(isMoving: Bool) {
        let now = (offset: history.verticalOffset, height: history.extentHeight, viewport: history.viewportHeight)
        let moved = lastSeen.map {
            $0.height == now.height && $0.viewport == now.viewport && abs($0.offset - now.offset) > 1
        } ?? false
        lastSeen = now
        let byReader = moved && !scrollsItself
        if !isMoving { scrollsItself = false }
        if byReader { staysAtEnd = isAtEnd }
        guard now.viewport >= 60, messages?.older == .ready,
              topLoading.shouldLoad(offset: now.offset, userDriven: byReader, key: messages?.firstID) else { return }
        Task { @MainActor [weak self] in self?.readEarlier() }
    }

    private func open(_ attachment: PersonalAgentAttachment) {
        guard let agent = center.selected, opening == nil else { return }
        if attachment.isImage {
            let item = ImageViewer.Item(name: attachment.name) { [center] in
                try? await center.download(attachment, for: agent.id).data
            }
            return ImageViewer.open([item], over: view.xamlRoot)
        }
        openings += 1
        let current = openings
        showFileNotice(nil, isWorking: true)
        opening = Task { [weak self, center] in
            let read: Result<PersonalAgentPreviewFile, any Swift.Error>
            do {
                read = .success(try PersonalAgentPreviewFile(download: try await center.download(attachment, for: agent.id)))
            } catch {
                read = .failure(error)
            }
            guard let self, current == self.openings, !Task.isCancelled else { return }
            self.opening = nil
            switch read {
            case let .success(file):
                self.showFileNotice(nil, isWorking: false)
                await AgentFileDialog.open(file, over: self.view, windowHandle: self.doors.windowHandle)
            case let .failure(error):
                self.showFileNotice(error as? PersonalAgentFailure ?? .attachmentUnavailable, isWorking: false)
            }
        }
    }

    private func stopOpening() {
        openings += 1
        opening?.cancel()
        opening = nil
        showFileNotice(nil, isWorking: false)
    }

    private func showFileNotice(_ failure: PersonalAgentFailure?, isWorking: Bool) {
        if let failure {
            fileNotice.child = AgentParts.notice(failure.message)
        } else if isWorking {
            let ring = ConversationStyle.spinner(size: 14)
            ring.horizontalAlignment = .center
            fileNotice.child = ring
        } else {
            fileNotice.child = nil
        }
        ConnectorSetupParts.show(fileNotice, when: fileNotice.child != nil)
    }
}
