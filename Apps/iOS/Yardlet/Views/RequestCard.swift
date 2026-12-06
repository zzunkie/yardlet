import SwiftUI
import YardletMobileCore
import YardletRemote

struct RequestCard: View {
    let item: RemoteItem
    let context: ItemContext

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(heading, systemImage: symbol)
                .font(.subheadline.weight(.semibold))
            if form != .approval, let message = item.message, !message.isEmpty {
                Text(message).font(.subheadline).textSelection(.enabled)
            }
            switch form {
            case .questions: QuestionForm(item: item, context: context)
            case .fields: FieldsForm(item: item, context: context)
            case .plan: PlanReview(item: item, context: context)
            case .handoff: HandoffAnswer(item: item, context: context)
            case .approval: ApprovalAnswer(item: item, context: context)
            }
            if item.moreOnMac == true, let note = macNote {
                Label(note, systemImage: "desktopcomputer")
                    .font(.footnote)
                    .foregroundStyle(YardletPalette.onSurfaceVariant)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(YardletPalette.surfaceContainer, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(YardletPalette.outlineVariant, lineWidth: 0.75)
        )
    }

    private enum Form { case questions, fields, plan, handoff, approval }

    private var form: Form {
        switch item.requestKind {
        case "question" where item.questionSteps?.isEmpty == false && answers: .questions
        case "form" where item.formFields?.isEmpty == false && item.choices?.isEmpty == false: .fields
        case "form" where item.questionSteps?.isEmpty == false && answers: .questions
        case "planReview": .plan
        case "browserHandoff": .handoff
        default: .approval
        }
    }

    private var answers: Bool {
        let options = item.options ?? []
        return options.contains("answer") || options.contains("answerSecret")
    }

    private var macNote: String? {
        if item.choices?.isEmpty == false && (item.requestKind == "approval" || item.formFields?.isEmpty == false) {
            return nil
        }
        if let note = item.macNote, !note.isEmpty { return note }
        return String(localized: "More answers are on your Mac.")
    }

    private var heading: String {
        switch item.requestKind {
        case "question": String(localized: "Question")
        case "planReview": String(localized: "Plan ready for review")
        case "form": String(localized: "Input requested")
        case "browserHandoff": String(localized: "Browser tab waiting")
        default: item.title.flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "Approval requested")
        }
    }

    private var symbol: String {
        switch item.requestKind {
        case "question": "questionmark.bubble"
        case "planReview": "list.bullet.clipboard"
        case "form": "square.and.pencil"
        case "browserHandoff": "safari"
        default: "hand.raised"
        }
    }
}

private struct ApprovalAnswer: View {
    let item: RemoteItem
    let context: ItemContext
    @State private var standing: RemoteChoice?
    @State private var noteFor: RemoteChoice?
    @State private var isAskingNote = false
    @State private var note = ""
    @State private var isSending = false
    @State private var isCommandOpen = false
    @State private var isCommandCut = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let command = item.command, !command.isEmpty {
                CommandText(command: command, isOpen: $isCommandOpen, isCut: $isCommandCut)
                if item.truncated == true {
                    Text("This command is too long to reach the phone whole. Allow it on your Mac.")
                        .font(.footnote)
                        .foregroundStyle(YardletPalette.onSurfaceVariant)
                }
            }
            if let detail = item.detail, !detail.isEmpty {
                Text(detail).font(.subheadline).foregroundStyle(YardletPalette.onSurfaceVariant).textSelection(.enabled)
            }
            if let message = item.message, !message.isEmpty {
                Text(message).font(.subheadline).textSelection(.enabled)
            }
            Group {
                if let choices = item.choices, !choices.isEmpty {
                    AnswerRow(answers: choices.map { choice in
                        Answer(id: choice.id, title: choice.title, role: choice.role,
                               locked: choice.role != "destructive" && hidesCommand) {
                            if choice.standing == true { standing = choice } else { choose(choice, note: nil) }
                        }
                    })
                    if let deny = choices.first(where: { $0.role == "destructive" }) {
                        Button("Deny and Say What to Do Instead…") {
                            noteFor = deny
                            note = ""
                            isAskingNote = true
                        }
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(YardletPalette.link)
                        .padding(.top, 2)
                    }
                } else {
                    legacyButtons
                }
            }
            .disabled(isSending || !context.session.isConnected)
        }
        .confirmationDialog(standing?.title ?? "", isPresented: Binding(get: { standing != nil },
                                                                        set: { if !$0 { standing = nil } }),
                            titleVisibility: .visible, presenting: standing) { choice in
            Button(choice.title) { choose(choice, note: nil) }
        } message: { _ in
            Text("This answer leaves a rule on your Mac beyond this task.")
        }
        .alert("What should it do instead?", isPresented: $isAskingNote, presenting: noteFor) { choice in
            TextField("Run only the unit tests", text: $note, axis: .vertical)
            Button("Deny") { choose(choice, note: note.isEmpty ? nil : note) }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var hidesCommand: Bool {
        guard let command = item.command, !command.isEmpty else { return false }
        return item.truncated == true || (isCommandCut && !isCommandOpen)
    }

    private var legacyButtons: some View {
        let defaults = ["deny": String(localized: "Deny"),
                        "allowForSession": String(localized: "Allow for This Session"),
                        "allowOnce": String(localized: "Allow Once")]
        let answers = MobileApproval.legacyAnswers(options: item.options ?? [], titles: item.optionTitles,
                                                   defaultTitles: defaults)
        return AnswerRow(answers: answers.compactMap { shown in
            guard let reply = RemoteApprovalAnswer(rawValue: shown.id) else { return nil }
            return Answer(id: shown.id, title: shown.title, role: shown.role,
                          locked: shown.role != "destructive" && hidesCommand) { answer(reply) }
        })
    }

    private func choose(_ choice: RemoteChoice, note: String?) {
        guard let requestID = item.requestId else { return }
        isSending = true
        Task {
            await context.session.perform(.chooseAnswer(taskID: context.taskID, requestID: requestID, choice: choice.id,
                                                        note: note))
            isSending = false
        }
    }

    private func answer(_ answer: RemoteApprovalAnswer) {
        guard let requestID = item.requestId else { return }
        isSending = true
        Task {
            await context.session.perform(.answerApproval(taskID: context.taskID, requestID: requestID, answer: answer))
            isSending = false
        }
    }
}

private struct Answer: Identifiable {
    let id: String
    let title: String
    let role: String
    var locked = false
    let action: () -> Void
}

private struct AnswerRow: View {
    let answers: [Answer]

    private var layout: MobileApproval.Layout {
        MobileApproval.layout(answers.map { MobileApproval.Answer(id: $0.id, title: $0.title, role: $0.role) })
    }

    private func shown(_ answer: MobileApproval.Answer?) -> Answer? {
        answer.flatMap { shown in answers.first { $0.id == shown.id } }
    }

    private var lead: Answer? { shown(layout.lead) }

    private var deny: Answer? { shown(layout.deny) }

    private var more: [Answer] { layout.more.compactMap(shown) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    secondaryButtons
                    if let lead { button(lead) }
                }
                VStack(spacing: 8) {
                    if let lead { button(lead) }
                    HStack(spacing: 8) { secondaryButtons }
                }
            }
            ForEach([deny, lead].compactMap { $0 }) { answer in
                if let note = MobileApproval.split(answer.title).note {
                    Text(verbatim: note)
                        .font(.caption)
                        .foregroundStyle(YardletPalette.onSurfaceVariant)
                }
            }
        }
    }

    @ViewBuilder
    private var secondaryButtons: some View {
        if let deny { button(deny) }
        if !more.isEmpty { moreMenu }
    }

    private func button(_ answer: Answer) -> some View {
        Button(action: answer.action) {
            Text(verbatim: MobileApproval.split(answer.title).answer)
                .lineLimit(1)
                .fixedSize()
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(CardButtonStyle(role: answer.role))
        .disabled(answer.locked)
    }

    private var moreMenu: some View {
        Menu {
            ForEach(more) { answer in
                let parts = MobileApproval.split(answer.title)
                Button(action: answer.action) {
                    Text(verbatim: parts.answer)
                    if let note = parts.note { Text(verbatim: note) }
                }
                .disabled(answer.locked)
            }
        } label: {
            HStack(spacing: 3) {
                Text("Allow More")
                    .lineLimit(1)
                    .fixedSize()
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.semibold))
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(CardButtonStyle(role: "secondary"))
        .disabled(more.allSatisfy(\.locked))
    }
}

private struct CommandText: View {
    let command: String
    @Binding var isOpen: Bool
    @Binding var isCut: Bool
    @State private var shownHeight: CGFloat = 0
    @State private var wholeHeight: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            text
                .lineLimit(isOpen ? nil : 3)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shownHeight = $0; measure() }
                .background(alignment: .topLeading) {
                    text
                        .fixedSize(horizontal: false, vertical: true)
                        .hidden()
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { wholeHeight = $0; measure() }
                }
                .padding(10)
                .background(YardletPalette.surfaceContainerLow, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(YardletPalette.outlineVariant, lineWidth: 0.5)
                )
            if isCut && (isOpen || wholeHeight > 0) {
                Button(isOpen ? "Show Less" : "Show Whole Command") { isOpen.toggle() }
                    .font(.footnote)
            }
        }
    }

    private var text: Text {
        Text(command).font(.system(.footnote, design: .monospaced))
    }

    private func measure() {
        guard !isOpen, shownHeight > 0, wholeHeight > 0 else { return }
        let cut = wholeHeight > shownHeight + 1
        if cut != isCut { isCut = cut }
    }
}

struct CardButtonStyle: ButtonStyle {
    let role: String
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(role == "primary" ? .semibold : .regular))
            .padding(.vertical, 12)
            .padding(.horizontal, 12)
            .foregroundStyle(foreground)
            .background(background.opacity(configuration.isPressed ? 0.7 : 1),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var foreground: Color {
        guard isEnabled else { return YardletPalette.onSurfaceVariant }
        return switch role {
        case "primary": YardletPalette.onPrimary
        case "destructive": YardletPalette.error
        default: YardletPalette.onSurface
        }
    }

    private var background: Color {
        guard isEnabled else { return YardletPalette.surfaceContainerHigh }
        return switch role {
        case "primary": YardletPalette.primary
        case "destructive": YardletPalette.errorContainer
        default: YardletPalette.surfaceContainerHighest
        }
    }
}

private struct QuestionForm: View {
    let item: RemoteItem
    let context: ItemContext
    @State private var picked: [String: Set<String>] = [:]
    @State private var written: [String: String] = [:]
    @State private var skipped: Set<String> = []
    @State private var isSending = false

    private var steps: [RemoteQuestionStep] { item.questionSteps ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(steps, id: \.id) { step in
                VStack(alignment: .leading, spacing: 8) {
                    if let header = step.header, !header.isEmpty {
                        Text(header).font(.caption.weight(.semibold)).foregroundStyle(YardletPalette.onSurfaceVariant).textCase(.uppercase)
                    }
                    if let text = step.text, !text.isEmpty {
                        ConversationText(text).font(.body).textSelection(.enabled)
                    }
                    ForEach(step.options, id: \.label) { option in
                        optionRow(option, step: step)
                    }
                    if step.custom {
                        Group {
                            if step.secret == true {
                                SecureField("Answer", text: binding(step.id))
                            } else {
                                TextField(step.options.isEmpty ? "Answer" : "Other answer", text: binding(step.id),
                                          prompt: .placeholder(step.options.isEmpty ? "Answer" : "Other answer"),
                                          axis: .vertical)
                            }
                        }
                        .textFieldStyle(.plain)
                        .padding(10)
                        .background(YardletPalette.surfaceContainerLow, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(YardletPalette.outlineVariant, lineWidth: 0.5)
                        )
                    }
                    if step.skippable {
                        Toggle("Skip this question", isOn: Binding(
                            get: { skipped.contains(step.id) },
                            set: { if $0 { skipped.insert(step.id) } else { skipped.remove(step.id) } }))
                            .font(.footnote)
                    }
                }
            }
            Button {
                submit()
            } label: {
                Text("Send Answer").frame(maxWidth: .infinity)
            }
            .buttonStyle(CardButtonStyle(role: "primary"))
            .disabled(!isComplete || isSending || !context.session.isConnected)
        }
    }

    private func binding(_ id: String) -> Binding<String> {
        Binding(get: { written[id] ?? "" }, set: { written[id] = $0 })
    }

    private func optionRow(_ option: RemoteQuestionStep.Option, step: RemoteQuestionStep) -> some View {
        let isPicked = picked[step.id, default: []].contains(option.label)
        return Button {
            var set = picked[step.id, default: []]
            if step.multiple {
                if isPicked { set.remove(option.label) } else { set.insert(option.label) }
            } else {
                set = isPicked ? [] : [option.label]
            }
            picked[step.id] = set
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: step.multiple ? (isPicked ? "checkmark.square.fill" : "square")
                      : (isPicked ? "largecircle.fill.circle" : "circle"))
                    .foregroundStyle(isPicked ? YardletPalette.primary : YardletPalette.onSurfaceVariant)
                VStack(alignment: .leading, spacing: 2) {
                    Text(option.label).foregroundStyle(.primary)
                    if let description = option.description, !description.isEmpty {
                        Text(description).font(.footnote).foregroundStyle(YardletPalette.onSurfaceVariant)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var isComplete: Bool {
        steps.allSatisfy { step in
            skipped.contains(step.id) || !picked[step.id, default: []].isEmpty
                || (step.custom && !(written[step.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private func submit() {
        guard let requestID = item.requestId else { return }
        let answers = steps.map { step -> RemoteQuestionAnswer in
            if skipped.contains(step.id) { return RemoteQuestionAnswer(questionId: step.id, skipped: true) }
            let options = step.options.map(\.label).filter { picked[step.id, default: []].contains($0) }
            let text = step.custom ? (written[step.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines) : ""
            return RemoteQuestionAnswer(questionId: step.id, options: options.isEmpty ? nil : options,
                                        text: text.isEmpty ? nil : text)
        }
        isSending = true
        Task {
            let sent = await context.session.perform(.answerQuestion(taskID: context.taskID, requestID: requestID,
                                                                     answers: answers))
            isSending = false
            if sent { written = [:] }
        }
    }
}

private struct PlanReview: View {
    let item: RemoteItem
    let context: ItemContext
    @State private var isExpanded = false
    @State private var isAskingReason = false
    @State private var reason = ""
    @State private var isSending = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let text = item.text, !text.isEmpty {
                MarkdownView(text: text, font: .subheadline)
                    .frame(maxHeight: isExpanded ? nil : 220, alignment: .top)
                    .clipped()
                Button(isExpanded ? "Show Less" : "Show Whole Plan") { isExpanded.toggle() }
                    .font(.footnote)
            }
            if (item.options ?? []).contains("keepPlanning") {
                Button {
                    reason = ""
                    isAskingReason = true
                } label: {
                    Text("Keep Planning…").frame(maxWidth: .infinity)
                }
                .buttonStyle(CardButtonStyle(role: "secondary"))
            }
            if (item.options ?? []).contains("approvePlan") {
                Button {
                    review(.approve, reason: nil)
                } label: {
                    Text("Approve Plan").frame(maxWidth: .infinity)
                }
                .buttonStyle(CardButtonStyle(role: "primary"))
            }
        }
        .disabled(isSending || !context.session.isConnected)
        .alert("What should change?", isPresented: $isAskingReason) {
            TextField("Split the migration first", text: $reason, axis: .vertical)
            Button("Keep Planning") { review(.keepPlanning, reason: reason.isEmpty ? nil : reason) }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func review(_ decision: RemotePlanDecision, reason: String?) {
        guard let requestID = item.requestId else { return }
        isSending = true
        Task {
            await context.session.perform(.reviewPlan(taskID: context.taskID, requestID: requestID, decision: decision,
                                                      reason: reason))
            isSending = false
        }
    }
}

private struct HandoffAnswer: View {
    let item: RemoteItem
    let context: ItemContext
    @Environment(\.openBrowserTab) private var openTab
    @State private var isSending = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let site = item.title, !site.isEmpty {
                Text(site).font(.body.weight(.medium))
            }
            if let reason = item.detail, !reason.isEmpty {
                Text(reason).font(.subheadline).foregroundStyle(YardletPalette.onSurfaceVariant)
            }
            if let openTab {
                Button {
                    openTab(item.tabId)
                } label: {
                    Label("Open Tab", systemImage: "globe").frame(maxWidth: .infinity)
                }
                .buttonStyle(CardButtonStyle(role: "secondary"))
            } else {
                Text("The tab is open on your Mac. Choose Hand Back once you finished the step there or elsewhere.")
                    .font(.footnote)
                    .foregroundStyle(YardletPalette.onSurfaceVariant)
            }
            AnswerRow(answers: [
                Answer(id: "decline", title: String(localized: "Decline"), role: "destructive") { answer(.decline) },
                Answer(id: "done", title: String(localized: "Hand Back"), role: "primary") { answer(.done) }
            ])
        }
        .disabled(isSending || !context.session.isConnected)
    }

    private func answer(_ answer: RemoteHandoffAnswer) {
        guard let requestID = item.requestId else { return }
        isSending = true
        Task {
            await context.session.perform(.answerHandoff(taskID: context.taskID, requestID: requestID, answer: answer))
            isSending = false
        }
    }
}

private struct FieldsForm: View {
    let item: RemoteItem
    let context: ItemContext
    @State private var values: [String: RemoteFormValue] = [:]
    @State private var isSending = false

    private var fields: [RemoteFormField] { item.formFields ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let detail = item.detail, !detail.isEmpty {
                Text(detail).font(.subheadline).foregroundStyle(YardletPalette.onSurfaceVariant)
            }
            ForEach(fields, id: \.id) { field in
                fieldView(field)
            }
            ForEach(orderedChoices, id: \.id) { choice in
                Button {
                    send(choice)
                } label: {
                    Text(choice.title).frame(maxWidth: .infinity)
                }
                .buttonStyle(CardButtonStyle(role: choice.role))
            }
        }
        .disabled(isSending || !context.session.isConnected)
        .onAppear {
            for field in fields where values[field.id] == nil {
                if let value = field.default { values[field.id] = value }
            }
        }
    }

    private var orderedChoices: [RemoteChoice] {
        let choices = item.choices ?? []
        return choices.filter { $0.role != "primary" } + choices.filter { $0.role == "primary" }
    }

    @ViewBuilder
    private func fieldView(_ field: RemoteFormField) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(field.required == true ? "\(field.label) *" : field.label).font(.subheadline.weight(.medium))
            if let description = field.description, !description.isEmpty {
                Text(description).font(.footnote).foregroundStyle(YardletPalette.onSurfaceVariant)
            }
            switch field.type {
            case "boolean":
                Toggle(field.label, isOn: Binding(get: { if case let .flag(on)? = values[field.id] { on } else { false } },
                                                  set: { values[field.id] = .flag($0) }))
                    .labelsHidden()
            case "choice":
                Picker(field.label, selection: Binding(
                    get: { if case let .text(value)? = values[field.id] { value } else { "" } },
                    set: { values[field.id] = .text($0) })) {
                    Text("Choose").tag("")
                    ForEach(field.options ?? [], id: \.value) { Text($0.title).tag($0.value) }
                }
                .pickerStyle(.menu)
            case "choices":
                ForEach(field.options ?? [], id: \.value) { option in
                    let list: [String] = if case let .list(list)? = values[field.id] { list } else { [] }
                    Toggle(option.title, isOn: Binding(
                        get: { list.contains(option.value) },
                        set: { on in
                            var next = list.filter { $0 != option.value }
                            if on { next.append(option.value) }
                            values[field.id] = .list(next)
                        }))
                }
            case "number", "integer":
                TextField(field.label, text: Binding(
                    get: { if case let .number(number)? = values[field.id] { number.formatted() } else { "" } },
                    set: { text in
                        if let number = Double(text) { values[field.id] = .number(number) } else { values[field.id] = nil }
                    }))
                    .keyboardType(field.type == "integer" ? .numberPad : .decimalPad)
                    .textFieldStyle(.roundedBorder)
            default:
                TextField(field.label, text: Binding(
                    get: { if case let .text(text)? = values[field.id] { text } else { "" } },
                    set: { values[field.id] = $0.isEmpty ? nil : .text($0) }), axis: .vertical)
                    .textInputAutocapitalization(field.format == "email" || field.format == "uri" ? .never : .sentences)
                    .keyboardType(field.format == "email" ? .emailAddress : field.format == "uri" ? .URL : .default)
                    .textFieldStyle(.roundedBorder)
            }
        }
    }

    private func send(_ choice: RemoteChoice) {
        guard let requestID = item.requestId else { return }
        isSending = true
        let values = choice.role == "primary" ? values : [:]
        Task {
            await context.session.perform(.chooseAnswer(taskID: context.taskID, requestID: requestID, choice: choice.id,
                                                        values: values))
            isSending = false
        }
    }
}
