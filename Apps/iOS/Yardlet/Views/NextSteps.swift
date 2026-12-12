import SwiftUI
import YardletRemote

struct NextStepDock: View {
    let session: HostSession
    let taskID: String
    let conversation: ConversationState
    @State private var taken: Set<String> = []

    var body: some View {
        if session.nextSteps, session.isConnected, conversation.pendingRequests.isEmpty,
           let header = conversation.turns.last?.header, !taken.contains(header.turnId) {
            let turnID = header.turnId
            if let questions = header.nextQuestions, !questions.isEmpty {
                CodexQuestionsDock(questions: questions) { reply in
                    let action: RemoteNextStep = header.status == "running" ? .answerWhileWorking : .answer
                    guard let reply else {
                        taken.insert(turnID)
                        return true
                    }
                    let sent = await session.nextStep(taskID, turnID: turnID, action: action, text: reply)
                    if sent { taken.insert(turnID) }
                    return sent
                }
                .id(turnID)
            } else if header.planToImplement != nil, session.task(taskID)?.running != true, conversation.queued.isEmpty {
                ImplementPlanDock {
                    let sent = await session.nextStep(taskID, turnID: turnID, action: .implementPlan, text: nil)
                    if sent { taken.insert(turnID) }
                }
                .id(turnID)
            }
        }
    }
}

private struct CodexQuestionsDock: View {
    let questions: [RemoteNextQuestion]
    let send: (String?) async -> Bool
    @State private var index = 0
    @State private var picked: [String: String] = [:]
    @State private var written: [String: String] = [:]
    @State private var skipped: Set<String> = []
    @State private var isSending = false

    private static let maxText = 4_000

    private var question: RemoteNextQuestion { questions[min(index, questions.count - 1)] }
    private var isLast: Bool { index >= questions.count - 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(questions.count > 1 ? String(localized: "Question \(index + 1) of \(questions.count)")
                                      : String(localized: "Question"),
                  systemImage: "questionmark.bubble")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(YardletPalette.onSurfaceVariant)
            Text(question.title)
                .font(.body.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
            if !question.options.isEmpty {
                ScrollView { options }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(maxHeight: 220)
                    .fixedSize(horizontal: false, vertical: true)
            }
            TextField(question.options.isEmpty ? "Answer" : "Other answer", text: Binding(
                get: { written[question.itemID] ?? "" },
                set: { text in
                    let clipped = String(text.prefix(Self.maxText))
                    written[question.itemID] = clipped
                    if !clipped.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { picked[question.itemID] = nil }
                    skipped.remove(question.itemID)
                }), prompt: .placeholder(question.options.isEmpty ? "Answer" : "Other answer"), axis: .vertical)
                .lineLimit(1...4)
                .padding(10)
                .background(YardletPalette.surfaceContainerLow, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(YardletPalette.outlineVariant, lineWidth: 0.5)
                )
            HStack(spacing: 8) {
                if index > 0 {
                    Button("Previous") { index -= 1 }
                        .buttonStyle(.borderless)
                }
                Button("Skip") { skip() }
                    .buttonStyle(.borderless)
                    .foregroundStyle(YardletPalette.onSurfaceVariant)
                Spacer(minLength: 8)
                Button {
                    if isLast { submit() } else { index += 1 }
                } label: {
                    Text(isLast ? "Send" : "Next").frame(minWidth: 80)
                }
                .buttonStyle(CardButtonStyle(role: "primary"))
                .disabled(!isAnswered(question) || (isLast && !isComplete))
            }
        }
        .disabled(isSending)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(YardletPalette.surface)
        .overlay(alignment: .top) { Rectangle().fill(YardletPalette.outlineVariant).frame(height: 0.5) }
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(question.options, id: \.self) { option in
                let isPicked = picked[question.itemID] == option
                Button {
                    picked[question.itemID] = isPicked ? nil : option
                    if !isPicked { written[question.itemID] = nil }
                    skipped.remove(question.itemID)
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: isPicked ? "largecircle.fill.circle" : "circle")
                            .foregroundStyle(isPicked ? Color.accentColor : YardletPalette.onSurfaceVariant)
                        Text(option).foregroundStyle(.primary).multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 7)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func isAnswered(_ question: RemoteNextQuestion) -> Bool {
        picked[question.itemID] != nil
            || !(written[question.itemID] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var isComplete: Bool {
        questions.allSatisfy { skipped.contains($0.itemID) || isAnswered($0) }
    }

    private func skip() {
        skipped.insert(question.itemID)
        picked[question.itemID] = nil
        written[question.itemID] = nil
        if isLast { submit() } else { index += 1 }
    }

    private func submit() {
        guard isComplete else { return }
        let answers = questions.compactMap { question -> CodexQuestionReply.Answer? in
            guard !skipped.contains(question.itemID) else { return nil }
            let words = picked[question.itemID]
                ?? (written[question.itemID] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return words.isEmpty ? nil : CodexQuestionReply.Answer(questionItemID: question.itemID, question: question.title,
                                                                   answer: words)
        }
        isSending = true
        Task {
            _ = await send(CodexQuestionReply.message(answers))
            isSending = false
        }
    }
}

private struct ImplementPlanDock: View {
    let implement: () async -> Void
    @State private var isSending = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Plan", systemImage: "list.bullet.clipboard")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(YardletPalette.onSurfaceVariant)
            Text("Implement this plan?").font(.body.weight(.medium))
            Button {
                isSending = true
                Task {
                    await implement()
                    isSending = false
                }
            } label: {
                Text("Yes, Implement This Plan").frame(maxWidth: .infinity)
            }
            .buttonStyle(CardButtonStyle(role: "primary"))
            .disabled(isSending)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(YardletPalette.surface)
        .overlay(alignment: .top) { Rectangle().fill(YardletPalette.outlineVariant).frame(height: 0.5) }
    }
}

enum CodexQuestionReply {
    struct Answer {
        let questionItemID: String
        let question: String
        let answer: String
    }

    static func message(_ answers: [Answer]) -> String? {
        guard !answers.isEmpty else { return nil }
        let entries = answers.map { answer in
            "{\"questionItemId\":\(json(answer.questionItemID)),\"question\":\(json(answer.question)),"
                + "\"answer\":\(json(answer.answer))}"
        }
        return "<send_user_message_question_reply>\n[\(entries.joined(separator: ","))]\n</send_user_message_question_reply>"
    }

    private static func json(_ text: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: text, options: [.fragmentsAllowed, .withoutEscapingSlashes]),
              let encoded = String(data: data, encoding: .utf8) else { return "\"\"" }
        return encoded
    }
}
