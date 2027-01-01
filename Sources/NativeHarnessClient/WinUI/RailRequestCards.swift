import Foundation
import WinUI

@MainActor
struct RailAnswers {
    let respond: @MainActor (SessionRailAgents.Agent, ConversationRequest, ConversationRequestResponse) -> Void
    let question: @MainActor (SessionRailAgents.Agent) -> (@MainActor (String) -> Void)?
}

@MainActor
final class RailRequestCards {
    private let look = RequestLook.current
    private let doors = RequestCardDoors(look: .current, planLook: .plan, floats: false)
    private var requests: [String: RequestCard] = [:]
    private var questions: [String: CodexQuestionCard] = [:]

    var heldFocus: [HeldFocus] {
        requests.values.compactMap(\.heldFocus) + questions.values.compactMap(\.heldFocus)
    }

    func place(_ agent: SessionRailAgents.Agent, in panel: StackPanel, answers: RailAnswers, workspaceURL: URL) {
        for request in agent.requests {
            let key = agent.id + "\n" + request.id
            let respond: (ConversationRequest, ConversationRequestResponse) -> Void = { answers.respond(agent, $0, $1) }
            let card = requests[key] ?? RequestCard(request: request, respond: respond, note: nil, workspaceURL: workspaceURL,
                                                    doors: doors)
            card.update(request, respond: respond, note: nil)
            requests[key] = card
            panel.children.append(card.claimed(by: panel))
        }
        guard !agent.questions.isEmpty else { return }
        let answer = answers.question(agent)
        let card = questions[agent.id] ?? CodexQuestionCard(questions: .asked(agent.questions), onAnswer: answer, look: look)
        card.update(questions: .asked(agent.questions), answers: nil, onAnswer: answer)
        questions[agent.id] = card
        panel.children.append(card.claimed(by: panel))
    }

    func keep(_ agents: [SessionRailAgents.Agent]) {
        let requestKeys = Set(agents.flatMap { agent in agent.requests.map { agent.id + "\n" + $0.id } })
        let questionKeys = Set(agents.filter { !$0.questions.isEmpty }.map(\.id))
        requests = requests.filter { requestKeys.contains($0.key) }
        questions = questions.filter { questionKeys.contains($0.key) }
    }
}
