import SwiftUI

struct PersonalAgentRequestActions {
    var respond: (PersonalAgentInputRequest, DotsInputResult) -> Void = { _, _ in }
    var check: (PersonalAgentInputRequest) -> Void = { _ in }
    var choose: (_ messageID: String, _ index: Int) -> Void = { _, _ in }
    var retryOption: () -> Void = {}
    var openLink: (URL) -> Bool = { _ in false }
}

struct PersonalAgentRequestCard: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Bindable var item: PersonalAgentInputRequest
    let actions: PersonalAgentRequestActions
    var openWeb: (() -> Void)?
    @State private var linkFailed: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            content
            footer
        }
        .modifier(ConversationRequestSurface())
        .accessibilityElement(children: .contain)
        .accessibilityLabel(words.state)
    }

    private var phase: PersonalAgentInputRequest.Phase { item.phase }
    private var words: PersonalAgentRequestWords { PersonalAgentRequestWords(item) }
    private var isWaiting: Bool { words.isWaiting }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Label(words.state, systemImage: icon)
                .labelStyle(.titleAndIcon)
                .font(.system(size: 12 * interfaceScale))
                .foregroundStyle(.secondaryText)
            Text(words.title)
                .font(.system(size: 13 * interfaceScale, weight: .semibold))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var icon: String {
        switch words.mark {
        case .done: "checkmark.circle"
        case .refused: "xmark.circle"
        case .expired: "clock"
        case .unknown: "questionmark.circle"
        case .elsewhere: "arrow.up.right.square"
        case .question: "questionmark.bubble"
        case .approval: "hand.raised"
        }
    }

    @ViewBuilder
    private var content: some View {
        switch item.request.kind {
        case let .approval(approval):
            approvalContent(approval)
        case let .form(form, _):
            if case .closed = phase {
                EmptyView()
            } else {
                CodexMCPElicitationFormView(form: form, input: $item.formInput, isAnswerable: phase == .answerable)
                if item.isSecureForm {
                    caution(L10n.string("What you type here stays only in memory. Yardlet clears it when you send, cancel or leave this conversation."),
                            systemImage: "lock", color: ParityTheme.text2)
                }
            }
        case let .unsupported(request):
            if let detail = request.detail, !detail.isEmpty { bodyText(detail) }
            if request.reason == .link, let link = PersonalAgentHandoff.url(request.link) {
                note(L10n.string("This request continues on a web page. Open it in your browser, finish there, then come back."))
                detailRow(L10n.string("Site"), link.host() ?? link.absoluteString)
                Button(L10n.string("Open in Browser")) { linkFailed = actions.openLink(link) ? nil : link }
                    .buttonStyle(.bordered)
                    .parityPointer()
                    .accessibilityLabel(L10n.string("Open in Browser"))
                if let linkFailed {
                    Text(L10n.format("Could not open %@.", linkFailed.host() ?? linkFailed.absoluteString))
                        .font(.yardlet(.caption, scale: interfaceScale)).foregroundStyle(.badTint)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if request.reason == .link, request.link != nil {
                note(L10n.string("This request opens a link that isn't a secure https address, so Yardlet doesn't open it."))
            } else {
                note(PersonalAgentRequestWords.reason(request.reason))
            }
            if let openWeb {
                Button(L10n.string("Open This Dot on the Web"), action: openWeb)
                    .parityLinkButton()
                    .font(.yardlet(.caption, scale: interfaceScale))
                    .parityPointer()
            }
        }
    }

    @ViewBuilder
    private func approvalContent(_ approval: DotsApproval) -> some View {
        if approval.family == .tool, !approval.message.isEmpty { bodyText(approval.message) }
        if let subtitle = approval.presentation.subtitle, !subtitle.isEmpty { note(subtitle) }
        if let origin = approval.origin { detailRow(L10n.string("Site"), origin) }
        if !approval.details.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(approval.details.enumerated()), id: \.offset) { _, detail in
                    detailRow(detail.name, detail.value)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ParityTheme.subtleFill, in: RoundedRectangle(cornerRadius: 8))
        }
        if isWaiting, !item.changes.isEmpty { changesBlock(item.changes) }
        if approval.presentation.isHighRisk, isWaiting {
            Label(L10n.string("Check the details before allowing this."), systemImage: "exclamationmark.triangle.fill")
                .font(.yardlet(.caption, scale: interfaceScale))
                .foregroundStyle(.warningTint)
        }
        if let limit = words.limit(of: approval) {
            if limit.locksIt { caution(limit.words, systemImage: "lock", color: ParityTheme.text2) } else { note(limit.words) }
        }
        if let parameters = approval.parameters {
            DisclosureGroup(L10n.string("Full parameters")) {
                ScrollView {
                    Text(DotsJSONText.pretty(parameters))
                        .font(.system(.caption, design: .monospaced)).fontDesign(nil)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 180)
            }
            .font(.yardlet(.caption, scale: interfaceScale))
            .foregroundStyle(.secondaryText)
        }
    }

    private func changesBlock(_ changes: [PersonalAgentApprovalPolicy.Change]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(L10n.string("Changed since you last allowed this"), systemImage: "exclamationmark.triangle.fill")
                .font(.yardlet(.caption, scale: interfaceScale).weight(.semibold))
                .foregroundStyle(.warningTint)
            ForEach(changes) { change in
                VStack(alignment: .leading, spacing: 2) {
                    Text(change.name)
                        .font(.yardlet(.caption2, scale: interfaceScale).weight(.semibold))
                        .foregroundStyle(.tertiaryText)
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(change.before ?? L10n.string("None"))
                            .strikethrough(change.before != nil)
                            .foregroundStyle(.secondaryText)
                        Image(systemName: "arrow.right").foregroundStyle(.secondaryText).accessibilityHidden(true)
                        Text(change.after ?? L10n.string("Removed")).fontWeight(.semibold)
                        if let difference = change.difference {
                            Text(difference).fontWeight(.semibold).foregroundStyle(.warningTint)
                        }
                    }
                    .font(.system(.caption, design: .monospaced)).fontDesign(nil)
                    .textSelection(.enabled)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.orange.opacity(0.35)))
    }

    private func caution(_ text: String, systemImage: String, color: Color) -> some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: systemImage)
        }
        .font(.yardlet(.caption, scale: interfaceScale))
        .foregroundStyle(color)
    }

    @ViewBuilder
    private var deadlineNote: some View {
        if let deadline = item.deadline, phase == .answerable {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                caution(PersonalAgentRequestWords.timeLeft(until: deadline, now: context.date), systemImage: "timer",
                        color: ParityTheme.text2)
            }
        } else if phase == .closed(.lapsed) {
            note(words.missed)
        }
    }

    private func detailRow(_ name: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name)
                .font(.yardlet(.caption2, scale: interfaceScale).weight(.semibold))
                .foregroundStyle(.tertiaryText)
            Text(value)
                .font(.system(.caption, design: .monospaced)).fontDesign(nil)
                .textSelection(.enabled)
                .lineLimit(6)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func bodyText(_ text: String) -> some View {
        Text(text)
            .font(.yardlet(.callout, scale: interfaceScale))
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.yardlet(.caption, scale: interfaceScale))
            .foregroundStyle(.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var footer: some View {
        if case .unsupported = item.request.kind {
            EmptyView()
        } else {
            deadlineNote
            switch phase {
            case .answerable, .sending:
                if let attempt = item.attempt { attemptNote(attempt) }
                buttons
            case .loading:
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    note(L10n.string("Checking this request…"))
                }
            case .unavailable:
                statusRow(L10n.string("This request can't be answered right now."))
            case .unconfirmed:
                statusRow(L10n.string("Couldn't confirm this request's status."))
            case .closed:
                EmptyView()
            }
        }
    }

    private func attemptNote(_ attempt: PersonalAgentInputRequest.Attempt) -> some View {
        Text(PersonalAgentRequestWords.problem(attempt))
            .font(.yardlet(.caption, scale: interfaceScale)).foregroundStyle(.badTint).fixedSize(horizontal: false, vertical: true)
    }

    private func statusRow(_ text: String) -> some View {
        HStack(spacing: 8) {
            note(text)
            Spacer(minLength: 8)
            if item.isChecking { ProgressView().controlSize(.small) }
            Button(L10n.string("Check status")) { actions.check(item) }
                .buttonStyle(.bordered)
                .parityPointer()
                .disabled(item.isChecking)
        }
    }

    private var buttons: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                if phase == .sending { ProgressView().controlSize(.small) }
                Spacer(minLength: 0)
                ForEach(words.answers) { answerButton($0) }
            }
            VStack(alignment: .trailing, spacing: 6) {
                if phase == .sending { ProgressView().controlSize(.small) }
                ForEach(words.answers) { answerButton($0) }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    @ViewBuilder
    private func answerButton(_ answer: PersonalAgentRequestWords.Answer) -> some View {
        let send = { if let result = answer.result { actions.respond(item, result) } }
        let disabled = answer.result == nil || phase != .answerable
        let role: ButtonRole? = answer.isDestructive ? .destructive : nil
        if answer.isPrimary {
            Button(answer.title, role: role, action: send)
                .parityPrimaryActionButton()
                .parityPointer()
                .disabled(disabled)
                .accessibilityLabel(answer.title)
        } else {
            Button(answer.title, role: role, action: send)
                .buttonStyle(.bordered)
                .parityPointer()
                .disabled(disabled)
                .accessibilityLabel(answer.title)
        }
    }
}

struct PersonalAgentOptionAnswerStatus: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Bindable var reply: PersonalAgentOptionReply
    let showsQuestion: Bool
    let actions: PersonalAgentRequestActions
    @State private var confirming: PersonalAgentConfirmation?
    @Environment(\.personalAgentConfirmationPrompt) private var prompt

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(reply.waitingWords)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if reply.needsRecovery {
                Button(L10n.string("Keep as a backup")) { ask(.keepUnreadableAnswer) }
            } else if reply.storageFailed {
                Button(L10n.string("Try again")) { reply.retrySave() }
            }
            if reply.pending != nil, !showsQuestion {
                Button(L10n.string("Stop waiting")) { if let id = reply.pending?.requestID { ask(.stopWaiting(id)) } }
            }
        }
        .disabled(reply.isSending)
        .font(.yardlet(.caption, scale: interfaceScale))
        .foregroundStyle(.secondaryText)
        .modifier(PersonalAgentConfirmationAlert(confirming: $confirming, confirm: confirm))
    }

    private func ask(_ confirmation: PersonalAgentConfirmation) {
        if let prompt { prompt.ask(confirmation) { confirm(confirmation) } } else { confirming = confirmation }
    }

    private func confirm(_ confirmation: PersonalAgentConfirmation) {
        switch confirmation {
        case let .stopWaiting(id): reply.discard(requestID: id)
        case .keepUnreadableAnswer: reply.recoverStorage()
        }
    }
}

struct PersonalAgentConfirmationAlert: ViewModifier {
    @Binding var confirming: PersonalAgentConfirmation?
    let confirm: @MainActor (PersonalAgentConfirmation) -> Void

    func body(content: Content) -> some View {
        let shown = confirming
        content.alert((shown ?? .stopWaiting("")).title,
                      isPresented: Binding { confirming != nil } set: { if !$0 { confirming = nil } },
                      presenting: shown) { confirmation in
            Button(L10n.string("Cancel"), role: .cancel) {}
            Button(confirmation.action) { confirm(confirmation) }
        } message: { confirmation in
            Text(confirmation.message)
        }
    }
}

@MainActor
struct PersonalAgentConfirmationPrompt {
    var ask: @MainActor (_ confirmation: PersonalAgentConfirmation, _ confirm: @escaping @MainActor () -> Void) -> Void
}

private struct PersonalAgentConfirmationPromptKey: EnvironmentKey {
    static let defaultValue: PersonalAgentConfirmationPrompt? = nil
}

extension EnvironmentValues {
    var personalAgentConfirmationPrompt: PersonalAgentConfirmationPrompt? {
        get { self[PersonalAgentConfirmationPromptKey.self] }
        set { self[PersonalAgentConfirmationPromptKey.self] = newValue }
    }
}

struct PersonalAgentOptionQuestion: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let messageID: String
    let picker: DotsOptionPicker
    let chosen: Int?
    let isAnswered: Bool
    @Bindable var reply: PersonalAgentOptionReply
    let actions: PersonalAgentRequestActions
    @State private var confirming: PersonalAgentConfirmation?
    @Environment(\.personalAgentConfirmationPrompt) private var prompt

    private var waitsHere: Bool { reply.pending?.replyToMessageID == messageID }
    private var isEnabled: Bool { !isAnswered && reply.pending == nil && !reply.isSending && !reply.storageFailed }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(picker.options.enumerated()), id: \.offset) { index, option in
                let isChosen = chosen == index || (waitsHere && reply.pending?.optionSelection == index)
                Button { actions.choose(messageID, index) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: isChosen ? "largecircle.fill.circle" : "circle")
                            .foregroundStyle(isChosen ? ParityTheme.accent : ParityTheme.text2)
                            .accessibilityHidden(true)
                        Text(option)
                            .font(.yardlet(.callout, scale: interfaceScale).weight(isChosen ? .semibold : .regular))
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(isChosen ? ParityTheme.selectedFill : ParityTheme.subtleFill, in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                .parityPointer()
                .disabled(!isEnabled)
                .accessibilityLabel(option)
                .accessibilityAddTraits(isChosen ? [.isButton, .isSelected] : .isButton)
            }
            status
        }
        .frame(maxWidth: 420, alignment: .leading)
        .modifier(PersonalAgentConfirmationAlert(confirming: $confirming) { confirmation in
            if case let .stopWaiting(id) = confirmation { reply.discard(requestID: id) }
        })
    }

    @ViewBuilder
    private var status: some View {
        if reply.isSending, waitsHere || reply.question == messageID {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(L10n.string("Sending your answer…"))
            }
            .font(.yardlet(.caption, scale: interfaceScale)).foregroundStyle(.secondaryText)
        } else if waitsHere, let problem = reply.problem {
            VStack(alignment: .leading, spacing: 6) {
                Text(PersonalAgentOptionReply.words(whileWaiting: problem))
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button(L10n.string("Send the same answer again"), action: actions.retryOption)
                    Button(L10n.string("Stop waiting")) {
                        guard let id = reply.pending?.requestID else { return }
                        if let prompt { prompt.ask(.stopWaiting(id)) { [reply] in reply.discard(requestID: id) } }
                        else { confirming = .stopWaiting(id) }
                    }
                }
            }
            .font(.yardlet(.caption, scale: interfaceScale)).foregroundStyle(.secondaryText)
        } else if !waitsHere, reply.pending == nil, reply.question == messageID, let problem = reply.problem {
            Text(PersonalAgentOptionReply.words(for: problem))
                .font(.yardlet(.caption, scale: interfaceScale)).foregroundStyle(.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
