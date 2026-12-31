import Foundation
import WinUI

@MainActor
final class AgentMessageList {
    struct Doors {
        var open: @MainActor (PersonalAgentAttachment) -> Void
        var openWeb: @MainActor (URL) -> Bool
    }

    private let center: PersonalAgentCenter
    private let doors: Doors
    private lazy var rows = KeyedRows<AgentMessage>(spacing: 0) { [weak self] entry in
        guard let self else { return Border() }
        return AgentMessageRow(entry.row, doors: self.rowDoors).element()
    }
    private var requests: [String: AgentRequestCard] = [:]
    private var questions: [String: AgentOptionQuestion] = [:]
    var isPaused = false {
        didSet { for card in requests.values { card.isPaused = isPaused } }
    }

    var view: StackPanel { rows.view }
    var elements: [(id: String, element: FrameworkElement)] { rows.elements }

    init(_ center: PersonalAgentCenter, doors: Doors) {
        self.center = center
        self.doors = doors
    }

    func read(_ messages: [PersonalAgentMessage], in conversation: PersonalAgentConversation, from agent: PersonalAgent,
              isInThread: Bool = false) -> [AgentMessage] {
        _ = CurrentDay.shared.start
        var rows = AgentMessage.rows(of: messages, from: agent, look: AgentAvatar.Look(agent, in: center).version,
                                     showsDays: !isInThread)
        let replies = conversation.replies
        let canReply = !isInThread && conversation.allowsReplies && agent.capabilities.contains(.replies)
        for index in rows.indices {
            let message = rows[index].message
            if message.author == .agent, !message.isDeleted {
                rows[index].request = conversation.requests[message.id].map(ObjectIdentifier.init)
                rows[index].option = conversation.optionState(of: message)
            }
            rows[index].isInThread = isInThread
            guard !isInThread else { continue }
            rows[index].canReply = canReply && !message.isDeleted
            if replies.quoted.contains(message.id) { rows[index].quote = replies.quote(for: message) }
            rows[index].thread = replies.indicators[message.id].map { .init(count: $0) }
        }
        return rows
    }

    func show(_ next: [AgentMessage]) {
        rows.show(next.map { .init(id: $0.message.id, row: $0) })
        let asking = Set(next.filter { $0.request != nil }.map(\.message.id))
        let choosing = Set(next.filter { $0.option != nil }.map(\.message.id))
        for (id, card) in requests where !asking.contains(id) {
            card.close()
            requests[id] = nil
        }
        for (id, question) in questions where !choosing.contains(id) {
            question.close()
            questions[id] = nil
        }
    }

    func ask(_ question: PersonalAgentConfirmation, then confirm: @escaping @MainActor () -> Void) {
        AgentParts.confirm(question.title, question.message, action: question.action, over: view, then: confirm)
    }

    private var rowDoors: AgentMessageRow.Doors {
        AgentMessageRow.Doors(
            look: { [center] in center.selected.map { .init($0, in: center) } },
            open: doors.open, openWeb: { [doors] in _ = doors.openWeb($0) },
            picture: { [center] picture in
                guard let agent = center.selected else { return nil }
                return await AgentPictures.of(center).picture(picture, for: agent.id, in: center)
            },
            retryPicture: { [center] picture in
                guard let agent = center.selected else { return }
                AgentPictures.of(center).retry(picture, for: agent.id)
            },
            asks: { [weak self] in self?.asks($0, in: $1) ?? [] },
            reply: { [center] in center.openReplies(to: $0, target: $1) })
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
                requests[id]?.isPaused = isPaused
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
            if let question = questions[id] { views.append(question.claimed(by: panel)) }
        }
        return views
    }
}
