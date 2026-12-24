import Foundation
import Observation
import UWP
import WinUI

@MainActor
final class NewTaskHomeReplyPane {
    let view = Grid()
    var onOpen: (SessionRecord.ID) -> Void = { _ in }
    var onClose: () -> Void = {}
    var onReplied: () -> Void = {}
    private(set) var sessionID: SessionRecord.ID?

    private let model: AppModel
    private let log: QAEventLog
    private let pace = RedrawPace()
    private let header = Grid()
    private let body = Grid()
    private let timeline = ConversationTimeline()
    private let composer: TaskComposer
    private let signIn: HarnessSignIn
    private let presentation: (SessionRecord) -> ConversationPresentation?
    private let answer: (ConversationRequest, ConversationRequestResponse, SessionRecord) -> Void
    private let askForFolder: () -> URL?
    private var offersSuggestionsIn: SessionRecord.ID?
    private var generation = 0
    private var shownHeader: Header?
    private var place = ""

    private struct Header: Equatable {
        var title: String
        var harness: HarnessKind
        var status: String?
    }

    init(model: AppModel, log: QAEventLog, signIn: HarnessSignIn,
         presentation: @escaping (SessionRecord) -> ConversationPresentation?,
         answer: @escaping (ConversationRequest, ConversationRequestResponse, SessionRecord) -> Void,
         askForFolder: @escaping () -> URL?) {
        self.model = model
        self.log = log
        self.presentation = presentation
        self.answer = answer
        self.askForFolder = askForFolder
        composer = TaskComposer(model: model, log: log, place: .home)
        self.signIn = signIn
        timeline.surface = .home
        make()
    }

    var links: ConversationLinks {
        get { timeline.links }
        set { timeline.links = newValue }
    }

    var windowHandle: () -> UInt64 {
        get { composer.windowHandle }
        set { composer.windowHandle = newValue }
    }

    private func make() {
        SidebarStyle.columns(view, [SidebarStyle.star])
        for height in [GridLength(value: 0, gridUnitType: .auto), GridLength(value: 0, gridUnitType: .auto)] {
            let row = RowDefinition()
            row.height = height
            view.rowDefinitions.append(row)
        }
        view.rowSpacing = 4
        header.columnSpacing = 8
        header.padding = Thickness(left: 10, top: 0, right: 0, bottom: 0)
        view.children.append(header)

        for height in [GridLength(value: 1, gridUnitType: .star), GridLength(value: 0, gridUnitType: .auto),
                       GridLength(value: 0, gridUnitType: .auto)] {
            let row = RowDefinition()
            row.height = height
            body.rowDefinitions.append(row)
        }
        body.children.append(timeline.view)
        try? Grid.setRow(composer.noticeView, 1)
        body.children.append(composer.noticeView)
        try? Grid.setRow(composer.view, 2)
        body.children.append(composer.view)
        try? Grid.setRow(body, 1)
        view.children.append(body)

        timeline.respond = { [weak self] request, response in self?.respond(request, response) }
        timeline.answerQuestion = { [weak self] _, answer in self?.answerQuestion(answer, whileWorking: false) }
        timeline.answerQuestionWhileWorking = { [weak self] _, answer in self?.answerQuestion(answer, whileWorking: true) }
        composer.onSent = { [weak self] in self?.onReplied() }
        composer.onEscape = { [weak self] in self?.onClose() }
        composer.onContinueElsewhere = { [weak self] in self?.onOpen($0) }
    }

    func setHeight(_ height: Double) {
        if body.height != height { body.height = height }
    }

    func focus() {
        composer.focus()
    }

    func show(_ id: SessionRecord.ID?) {
        guard id != sessionID else { return }
        sessionID = id
        generation += 1
        shownHeader = nil
        timeline.signIn = id.map { ConversationSignInDoor(signIn: signIn, taskID: $0) }
        composer.show(id)
        guard let id, let session = model.store.sessions.first(where: { $0.id == id }) else {
            timeline.show(nil, conversationID: nil)
            return
        }
        place = model.taskPlaceNames()(session)
        log.write("home reply: \(session.title)")
        model.prefetchSavedConversation(of: id)
        follow()
    }

    private func follow() {
        pace.draw { draw() }
    }

    private func draw() {
        guard let id = sessionID else { return }
        let current = generation
        let (session, conversation, status) = withObservationTracking {
            let session = model.store.sessions.first { $0.id == id }
            return (session, session.flatMap(presentation), session.flatMap { session in
                SidebarTaskIndicatorProjection.status(
                    of: session, detail: model.taskAttentionDetails[session.id],
                    isShellBusy: model.shellBusySessionIDs.contains(session.id))
            })
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.pace.drawSoon { [weak self] in self?.follow() }
            }
        }
        guard let session else { return }
        let line = Header(title: session.title, harness: session.harness, status: status?.accessibilityName)
        if line != shownHeader {
            shownHeader = line
            drawHeader(line)
        }
        if session.id != offersSuggestionsIn {
            offersSuggestionsIn = session.id
            timeline.suggestions = model.taskSuggestionActions(for: session, askForFolder: askForFolder) { [weak self] id in
                self?.model.revealTask(id)
            }
        }
        timeline.workspaceURL = session.workspaceURL
        timeline.show(conversation, conversationID: session.id.uuidString)
    }

    private func respond(_ request: ConversationRequest, _ response: ConversationRequestResponse) {
        guard let id = sessionID, let session = model.store.sessions.first(where: { $0.id == id }) else { return }
        let waitsOn = (model.railChildWait(session)?.requests ?? []).contains { $0.id != request.id }
        answer(request, response, session)
        if !waitsOn { onReplied() }
    }

    private func answerQuestion(_ answer: String, whileWorking: Bool) {
        guard let id = sessionID, let session = model.store.sessions.first(where: { $0.id == id }) else { return }
        Task {
            await model.submitCodex(CodexComposerDraft(inputs: [.text(answer)]),
                                    action: whileWorking ? .steer : .automatic, to: session)
        }
        onReplied()
    }

    private func drawHeader(_ line: Header) {
        header.children.clear()
        header.columnDefinitions.clear()
        SidebarStyle.columns(header, [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star,
                                      SidebarStyle.auto, SidebarStyle.auto])
        header.children.append(ComposerParts.glyph(Self.replyGlyph, size: 11, color: WindowsTheme.accent))
        if let icon = HarnessIcon.element(for: line.harness, size: 14) {
            icon.verticalAlignment = .center
            try? Grid.setColumn(icon, 1)
            header.children.append(icon)
        }
        let title = ComposerParts.label(line.title, size: 14, color: WindowsTheme.text, weight: 600)
        title.maxWidth = 360
        try? Grid.setColumn(title, 2)
        header.children.append(title)
        let facts = ComposerParts.label(([place] + (line.status.map { [$0] } ?? [])).joined(separator: " · "),
                                        size: 12, weight: 400)
        try? Grid.setColumn(facts, 3)
        header.children.append(facts)
        let open = ComposerParts.iconButton(Self.openGlyph, name: L10n.string("Open task"), size: 12,
                                            foreground: WindowsTheme.secondaryText, fill: nil, radius: 6)
        open.click.addHandler { [weak self] _, _ in
            guard let self, let id = self.sessionID else { return }
            self.onOpen(id)
        }
        try? Grid.setColumn(open, 4)
        header.children.append(open)
        let close = ComposerParts.iconButton(ComposerParts.Glyph.remove, name: L10n.string("Close preview"), size: 11,
                                             foreground: WindowsTheme.secondaryText, fill: nil, radius: 6)
        close.click.addHandler { [weak self] _, _ in self?.onClose() }
        try? Grid.setColumn(close, 5)
        header.children.append(close)
        try? AutomationProperties.setName(header, L10n.string("Conversation preview"))
    }

    private static let replyGlyph = "\u{E97A}"
    private static let openGlyph = "\u{E8A7}"
}
