import SwiftUI

struct NewTaskHomeReplyServices {
    var content: (SessionRecord, NewTaskHomeReplyHooks) -> AnyView
    var isShownElsewhere: (UUID) -> Bool = { _ in false }
    var focus: (UUID) -> Void = { _ in }
}

struct NewTaskHomeReplyHooks {
    var leave: () -> Void = {}
    var enterLists: () -> Bool = { false }
    var replied: () -> Void = {}
}

extension ComposerActions {
    func replying(_ hooks: NewTaskHomeReplyHooks) -> ComposerActions {
        var actions = self
        let send = self.send
        actions.send = { input in
            send(input)
            hooks.replied()
        }
        actions.submitCodex = submitCodex.map { submit in
            { draft, action in
                submit(draft, action)
                hooks.replied()
            }
        }
        actions.submitFollowUp = submitFollowUp.map { submit in
            { input, action in
                submit(input, action)
                hooks.replied()
            }
        }
        actions.escape = hooks.leave
        actions.tab = hooks.enterLists
        return actions
    }
}

extension ConversationActions {
    func replying(_ hooks: NewTaskHomeReplyHooks, waitsBeyond: @escaping (String) -> Bool) -> ConversationActions {
        var actions = self
        func answering(_ requestID: String, _ answer: () -> Void) {
            let waitsOn = waitsBeyond(requestID)
            answer()
            if !waitsOn { hooks.replied() }
        }
        let decide = self.decide
        actions.decide = { id, decision in answering(id) { decide(id, decision) } }
        actions.chooseOption = chooseOption.map { choose in
            { id, option in answering(id) { choose(id, option) } }
        }
        actions.answer = answer.map { answer in
            { id, value in answering(id) { answer(id, value) } }
        }
        let respond = respondToCodexRequest
        actions.respondToCodexRequest = { id, response in answering(id) { respond(id, response) } }
        actions.answerQuestion = answerQuestion.map { answer in
            { text in
                answer(text)
                hooks.replied()
            }
        }
        actions.answerQuestionWhileWorking = answerQuestionWhileWorking.map { answer in
            { text in
                answer(text)
                hooks.replied()
            }
        }
        return actions
    }
}

struct NewTaskHomeReplyHeader: View {
    let session: SessionRecord
    let place: String
    let status: String?
    let onOpen: () -> Void
    let onClose: () -> Void
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrowshape.turn.up.left")
                .font(.system(size: 11 * interfaceScale, weight: .semibold))
                .foregroundStyle(ParityTheme.accent)
                .accessibilityHidden(true)
            HarnessIdentityIcon(harness: session.harness, size: 14 * interfaceScale)
                .accessibilityHidden(true)
            Text(session.title)
                .font(.system(size: 14 * interfaceScale, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(1)
            Text(([place] + (status.map { [$0] } ?? [])).joined(separator: " · "))
                .font(.system(size: 12 * interfaceScale))
                .foregroundStyle(.secondaryText)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            ParityIconButton(systemName: "arrow.up.forward.square", help: L10n.string("Open task"), action: onOpen)
            ParityIconButton(systemName: "xmark", help: L10n.string("Close preview"), action: onClose)
        }
        .padding(.leading, 10)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.string("Conversation preview"))
    }
}
