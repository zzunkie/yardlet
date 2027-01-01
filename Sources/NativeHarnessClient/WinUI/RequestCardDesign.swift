import Foundation
import WinUI

extension RequestCard {
    func drawDesign() {
        let look = shownLook, steps = request.form?.questionSteps ?? []
        denial = nil
        content.spacing = look.gap
        RequestDesignParts.dress(view, isFloating: doors.floats)
        if case let .planReview(plan) = request.form { return drawPlan(plan) }
        content.children.append(designHeader(steps))
        if request.descriptionHeadline == nil, steps.isEmpty, let detail = request.detail, !detail.isEmpty,
           request.preview?.repeats(detail) != true {
            content.children.append(Self.text(detail, size: ConversationStyle.calloutSize, muted: true))
        }
        if let preview = request.preview {
            content.children.append(previewView(preview))
        } else if let command = request.command {
            content.children.append(codeBox(command))
        }
        if steps.isEmpty, let context = request.codexContext {
            providerContext(context, in: content, leavingOut: responses.isEmpty ? nil : "cwd")
        }
        if !steps.isEmpty, questionForm(steps, in: content) { return }
        if case let .mcpForm(form) = request.form { mcpForm(form, in: content) }
        if responses.isEmpty {
            noAnswers()
        } else if isExplaining, takesReason {
            explainDenial()
        } else {
            content.children.append(designAnswers())
        }
    }

    func drawClosed() -> Bool {
        guard request.form == nil, let closure = request.closure else { return false }
        var words = [request.title]
        if case let .runtimeStopped(message) = closure { words.append(message) }
        let said = ([closure.title] + words).filter { !$0.isEmpty }.joined(separator: " · ")
        let line = RequestParts.outcomeLine(closure == .timedOut ? ConversationStyle.Glyph.clock : "\u{E7A6}", said)
        let hint = [said, request.method].compactMap(\.self).joined(separator: "\n")
        try? ToolTipService.setToolTip(line, hint)
        content.spacing = 0
        RequestParts.dress(view, as: .plain)
        content.children.append(line)
        return true
    }

    private var takesReason: Bool { doors.takesReason && request.isPlainProviderPermission }

    private func designHeader(_ steps: [ConversationQuestionStep]) -> Grid {
        let question = ConversationQuestionStepper(steps: steps, index: questionIndex).current?.text
        let title = question.flatMap { $0.isEmpty ? nil : $0 } ?? request.descriptionHeadline ?? request.title
        let changesFile = switch request.preview {
        case .edits?, .write?: request.form == nil
        default: false
        }
        return RequestDesignParts.header(changesFile ? ConversationStyle.Glyph.edit : waitingSymbol, title,
                                         isWhole: !steps.isEmpty, behind: waitingLine(), hint: request.method)
    }

    func waitingLine() -> TextBlock {
        let behind = ConversationStyle.text("", size: ConversationStyle.captionSize, tone: .secondary, selectable: false,
                                            wraps: false)
        self.behind = behind
        showBehind()
        return behind
    }

    func noAnswers() {
        let words = respond == nil ? note
            : request.unanswerableReason ?? L10n.string("This Codex request needs a structured response.")
        if let words { content.children.append(Self.text(words, size: ConversationStyle.captionSize, muted: true)) }
    }

    private func designAnswers() -> Grid {
        let order = RequestAnswerOrder(responses)
        let place = request.workingDirectory.map { path in
            ConversationStyle.prose(L10n.format("Runs in %@", RequestLocation.abbreviated(path)),
                                    size: ConversationStyle.captionSize, tone: .secondary)
        }
        let items = order.parts.map { part -> RequestAnswerRow.Item in
            switch part {
            case let .other(response): .init(answer(response, title: response.title))
            case let .main(response, title): .init(answer(response, title: title))
            case let .denial(first, more): .init(denialButton(first, more: more))
            case let .wider(wider): .init(widerButton(wider))
            }
        }
        return RequestAnswerRow.make(leading: place, items, lastIsMain: order.hasMain)
    }

    func designAnswer(_ response: ConversationRequestResponse) -> Button {
        let isForm = response.route == .structured
        return answer(response, title: isForm ? L10n.string("Answer") : response.title,
                      key: isForm ? SendShortcut.return.sendSymbol : nil)
    }

    private func answer(_ response: ConversationRequestResponse, title: String, key: String? = nil) -> Button {
        let button = RequestParts.button(title, key: key ?? composerKey(for: response), isPrimary: response.role == .primary,
                                         look: shownLook) { [weak self] in self?.send(response) }
        Self.suppressFocusVisual(button)
        refreshers.append { [unowned self] in button.isEnabled = self.isOffered(response) }
        return button
    }

    private func denialButton(_ first: ConversationRequestResponse, more: [ConversationRequestResponse]) -> ContentControl {
        guard !more.isEmpty || takesReason else {
            let button = answer(first, title: first.title)
            denial = button
            return button
        }
        var choices = more.map { choice($0, title: $0.title) }
        if takesReason {
            choices.append(.init(title: L10n.string("Deny and explain…")) { [weak self] in self?.explain(true) })
        }
        let button = split(first, title: first.title, hint: L10n.string("More ways to deny"), choices: choices)
        denial = button
        return button
    }

    private func widerButton(_ wider: [ConversationRequestResponse]) -> ContentControl {
        let first = wider[0], line = ConversationRequestControls.scopeLine(first)
        guard wider.count > 1 else {
            let button = answer(first, title: line.name)
            HoverHint.show(line.scope ?? first.title, on: button)
            return button
        }
        let choices = wider.map { response in
            let line = ConversationRequestControls.scopeLine(response)
            return choice(response, title: [line.name, line.scope].compactMap(\.self).joined(separator: "\n"))
        }
        let hint = [line.scope ?? first.title, L10n.string("More allow options")].joined(separator: "\n")
        return split(first, title: line.name, hint: hint, choices: choices)
    }

    private func split(_ first: ConversationRequestResponse, title: String, hint: String,
                       choices: [RequestDesignParts.Choice]) -> SplitButton {
        let button = RequestDesignParts.splitButton(title, key: composerKey(for: first), hint: hint, choices: choices,
                                                    refreshers: &refreshers) { [weak self] in
            guard let self, self.isOffered(first) else { return }
            self.send(first)
        }
        refreshers.append { [unowned self] in button.isEnabled = self.isOffered(first) || choices.contains { $0.isOffered() } }
        return button
    }

    private func choice(_ response: ConversationRequestResponse, title: String) -> RequestDesignParts.Choice {
        let isOffered: @MainActor () -> Bool = { [weak self] in self?.isOffered(response) == true }
        return .init(title: title, hint: response.title, isOffered: isOffered) { [weak self] in
            guard let self, self.isOffered(response) else { return }
            self.send(response)
        }
    }

    func isOffered(_ response: ConversationRequestResponse) -> Bool {
        responses.contains(response) && request.route(for: response, input: input) != nil
    }

    func explain(_ isExplaining: Bool) {
        typing.take()
        self.isExplaining = isExplaining
        draw()
        Task { @MainActor [weak self] in
            guard let self else { return }
            try? self.view.updateLayout()
            guard let next = isExplaining ? self.fields.first : self.denial else { return }
            _ = try? next.focus(.programmatic)
            if !isExplaining { next.leaveOutQuickPress() }
        }
    }

    private func explainDenial() {
        let field = reasonField(L10n.string("Tell Claude why"))
        let cancel = RequestDesignParts.quietButton(L10n.string("Cancel")) { [weak self] in self?.explain(false) }
        let deny = RequestParts.button(L10n.string("Deny"), isPrimary: true, look: shownLook) { [weak self] in
            guard let self else { return }
            self.typing.take()
            self.send(RequestAnswerOrder.denial(saying: self.input.reason))
        }
        Self.suppressFocusVisual(deny)
        content.children.append(field)
        content.children.append(RequestAnswerRow.make([.init(cancel), .init(deny)]))
    }
}
