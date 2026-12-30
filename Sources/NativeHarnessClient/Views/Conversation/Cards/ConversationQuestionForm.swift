import SwiftUI

struct ConversationQuestionStepsView<Finish: View>: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let steps: [ConversationQuestionStep]
    @Binding var input: ConversationRequestFormInput
    @Binding var index: Int
    let isAnswerable: Bool
    let submit: () -> Void
    @ViewBuilder let finish: () -> Finish

    @FocusState private var focus: Focus?
    @State private var hovered: String?
    @Environment(\.designQuestionInHeader) private var questionInHeader

    private enum Focus: Hashable {
        case form
        case customAnswer(String)
    }

    private var stepper: ConversationQuestionStepper { ConversationQuestionStepper(steps: steps, index: index) }

    var body: some View {
        let stepper = stepper
        if let step = stepper.current {
            VStack(alignment: .leading, spacing: ParitySpace.s8) {
                if !questionInHeader, let text = step.text, !text.isEmpty {
                    Text(text)
                        .font(.parity(.body, weight: .semibold, scale: interfaceScale))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let hint = step.hint, !hint.isEmpty {
                    Text(hint)
                        .font(.parity(.control, scale: interfaceScale))
                        .foregroundStyle(ParityTheme.text2)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if step.allowsMultipleSelections, !NewDesign.isOn {
                    Text(L10n.string("Choose one or more"))
                        .font(.parity(.caption, scale: interfaceScale))
                        .foregroundStyle(.secondaryText)
                }
                if step.isFreeTextOnly {
                    answerField(step)
                } else if step.showsPreviews {
                    optionsWithPreview(step)
                } else {
                    optionList(step, previewUnderPicked: false)
                }
                if isAnswerable {
                    stepButtons(step, stepper: stepper)
                }
            }
            .focusable(isAnswerable)
            .focused($focus, equals: .form)
            .focusEffectDisabled()
            .onKeyPress(phases: .down) { press in handle(press, step: step) }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(accessibilityTitle(step, stepper: stepper))
        }
    }

    private func optionList(_ step: ConversationQuestionStep, previewUnderPicked: Bool) -> some View {
        let pickedPreview = previewUnderPicked ? step.preview(for: input.answer(for: step)) : nil
        let picked = input.answer(for: step)?.options.first
        return VStack(alignment: .leading, spacing: NewDesign.isOn ? 2 : ParitySpace.s4) {
            ForEach(Array(step.options.enumerated()), id: \.element.label) { number, option in
                optionRow(step, option: option, number: number + 1)
                if let pickedPreview, option.label == picked {
                    ConversationQuestionPreview(markdown: pickedPreview)
                }
            }
            if step.allowsCustomAnswer {
                customAnswerRow(step, number: step.options.count + 1)
            }
        }
    }

    private func optionsWithPreview(_ step: ConversationQuestionStep) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: ConversationQuestionPreview.spacing) {
                optionList(step, previewUnderPicked: false)
                    .frame(width: ConversationQuestionPreview.optionsWidth)
                ConversationQuestionPreview(markdown: step.preview(for: input.answer(for: step)))
                    .frame(minWidth: ConversationQuestionPreview.minimumWidth,
                           idealWidth: ConversationQuestionPreview.minimumWidth, maxWidth: .infinity)
            }
            optionList(step, previewUnderPicked: true)
        }
    }

    @ViewBuilder
    private func numberHint(_ number: Int) -> some View {
        if isAnswerable, number <= 9 {
            Text(verbatim: "\(number)")
                .font(.parity(.caption, scale: interfaceScale).monospacedDigit())
                .foregroundStyle(.secondaryText)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func optionRow(_ step: ConversationQuestionStep, option: PermissionQuestionOption, number: Int) -> some View {
        let isSelected = input.answer(for: step)?.options.contains(option.label) == true
        if NewDesign.isOn {
            DesignQuestionOptionRow(option: option, number: number, allowsMany: step.allowsMultipleSelections,
                                    isSelected: isSelected, isAnswerable: isAnswerable,
                                    isRecommended: option.label == step.recommendedOption) {
                input.toggle(option.label, for: step)
                focus = .form
            }
        } else {
            legacyOptionRow(step, option: option, number: number, isSelected: isSelected)
        }
    }

    private func legacyOptionRow(_ step: ConversationQuestionStep, option: PermissionQuestionOption, number: Int,
                                 isSelected: Bool) -> some View {
        Button {
            input.toggle(option.label, for: step)
            focus = .form
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: ParitySpace.s8) {
                Image(systemName: Self.indicator(multiple: step.allowsMultipleSelections, isOn: isSelected))
                    .font(.parity(.control, scale: interfaceScale))
                    .foregroundStyle(isSelected ? ParityTheme.accent : ParityTheme.text2)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: ParitySpace.s8) {
                        Text(option.label)
                            .font(.parity(.control, weight: isSelected ? .medium : .regular, scale: interfaceScale))
                            .fixedSize(horizontal: false, vertical: true)
                        if option.label == step.recommendedOption {
                            Text(L10n.string("Recommended"))
                                .font(.parity(.caption, scale: interfaceScale))
                                .foregroundStyle(.secondaryText)
                                .fixedSize()
                        }
                    }
                    if let description = option.description, !description.isEmpty {
                        Text(description)
                            .font(.parity(.caption, scale: interfaceScale))
                            .foregroundStyle(.secondaryText)
                            .lineSpacing(1)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: ParitySpace.s8)
                numberHint(number)
            }
            .contentShape(Rectangle())
            .padding(.horizontal, ConversationRequestSurface.optionInset)
            .padding(.vertical, ParitySpace.s8)
            .background(Self.rowFill(isSelected: isSelected, isHovered: hovered == option.label && isAnswerable),
                        in: RoundedRectangle(cornerRadius: ParityRadius.row))
        }
        .buttonStyle(.plain)
        .parityPointer()
        .pointerHover { hovered = $0 ? option.label : (hovered == option.label ? nil : hovered) }
        .disabled(!isAnswerable)
        .accessibilityLabel(option.label == step.recommendedOption
                            ? option.label + ", " + L10n.string("Recommended") : option.label)
        .accessibilityValue(option.description ?? "")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private func customAnswerRow(_ step: ConversationQuestionStep, number: Int) -> some View {
        let isChosen = input.isCustomAnswerChosen(for: step)
        return HStack(alignment: .firstTextBaseline, spacing: NewDesign.isOn ? ParitySpace.s12 : ParitySpace.s8) {
            Button {
                input.chooseCustomAnswer(for: step)
                focus = .customAnswer(step.id)
            } label: {
                if NewDesign.isOn {
                    DesignQuestionMark(allowsMany: step.allowsMultipleSelections, isOn: isChosen)
                        .centeredOnCapHeight(ofTextSize: ParityType.control.size * interfaceScale)
                } else {
                    Image(systemName: Self.indicator(multiple: step.allowsMultipleSelections, isOn: isChosen))
                        .font(.parity(.control, scale: interfaceScale))
                        .foregroundStyle(isChosen ? ParityTheme.accent : ParityTheme.text2)
                }
            }
            .buttonStyle(.plain)
            .parityPointer()
            .disabled(!isAnswerable)
            .accessibilityHidden(true)
            textField(step, placeholder: L10n.string("Type your own answer"), isBordered: false)
                .font(.parity(.control, scale: interfaceScale))
                .accessibilityLabel(L10n.string("Other"))
            numberHint(number)
        }
        .padding(.horizontal, ConversationRequestSurface.optionInset)
        .padding(.vertical, ParitySpace.s8)
        .frame(minHeight: NewDesign.isOn ? 38 * interfaceScale : nil)
        .background(Self.rowFill(isSelected: isChosen, isHovered: false),
                    in: RoundedRectangle(cornerRadius: NewDesign.isOn ? 12 : ParityRadius.row, style: .continuous))
    }

    private func answerField(_ step: ConversationQuestionStep) -> some View {
        textField(step, placeholder: L10n.string("Answer"), isBordered: true)
            .accessibilityLabel(step.text ?? L10n.string("Answer"))
    }

    @ViewBuilder
    private func textField(_ step: ConversationQuestionStep, placeholder: String, isBordered: Bool) -> some View {
        let text = Binding(
            get: { input.text[step.id] ?? "" },
            set: { input.setCustomAnswer($0, for: step) }
        )
        let field = Group {
            if step.isSecret {
                SecureField(designPrompt: placeholder, text: text)
            } else {
                TextField(designPrompt: placeholder, text: text, axis: .vertical)
                    .lineLimit(1...4)
                    .wrapsBetweenWords()
            }
        }
        .disabled(!isAnswerable)
        .focused($focus, equals: .customAnswer(step.id))
        .onSubmit { goOn(from: step) }
        if isBordered {
            field.conversationRequestField()
        } else {
            field.textFieldStyle(.plain)
        }
    }

    static func rowFill(isSelected: Bool, isHovered: Bool) -> Color {
        isSelected ? ParityTheme.selectedFill : (isHovered ? ParityTheme.hoverFill : .clear)
    }

    static func indicator(multiple: Bool, isOn: Bool) -> String {
        if multiple { return isOn ? "checkmark.square.fill" : "square" }
        return isOn ? "largecircle.fill.circle" : "circle"
    }

    @ViewBuilder
    private func stepButtons(_ step: ConversationQuestionStep, stepper: ConversationQuestionStepper) -> some View {
        if NewDesign.isOn {
            DesignQuestionFooter(stepper: stepper, allowsMany: step.allowsMultipleSelections,
                                 goBack: stepper.hasPrevious ? { move(by: -1) } : nil) {
                if step.canSkip {
                    Button(L10n.string("Skip")) { skip(step) }
                        .designButton(.secondary)
                }
                if stepper.isLast {
                    finish()
                } else {
                    Button(L10n.string("Next")) { goOn(from: step) }
                        .designButton(.primary)
                        .disabled(!input.isSettled(step))
                        .help(stepper.blocker(input) ?? "")
                }
            }
        } else {
            legacyStepButtons(step, stepper: stepper)
        }
    }

    private func legacyStepButtons(_ step: ConversationQuestionStep, stepper: ConversationQuestionStepper) -> some View {
        HStack(spacing: ParitySpace.s8) {
            Spacer(minLength: 0)
            if step.canSkip {
                Button(L10n.string("Skip")) { skip(step) }
                    .buttonStyle(.bordered)
                    .parityPointer()
                    .accessibilityLabel(L10n.string("Skip"))
            }
            if stepper.isLast {
                finish()
            } else {
                Button(L10n.string("Next")) { goOn(from: step) }
                    .parityPrimaryActionButton()
                    .parityPointer()
                    .disabled(!input.isSettled(step))
                    .help(stepper.blocker(input) ?? "")
                    .accessibilityLabel(L10n.string("Next"))
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private func move(by offset: Int) {
        var stepper = stepper
        stepper.move(to: stepper.index + offset)
        index = stepper.index
        focus = .form
    }

    private func goOn(from step: ConversationQuestionStep) {
        guard input.isSettled(step) else { return }
        let stepper = stepper
        if !stepper.isLast {
            move(by: 1)
        } else if let waiting = stepper.firstUnsettled(input) {
            index = waiting
        } else {
            submit()
        }
    }

    private func skip(_ step: ConversationQuestionStep) {
        input.skip(step)
        goOn(from: step)
    }

    private func handle(_ press: KeyPress, step: ConversationQuestionStep) -> KeyPress.Result {
        guard isAnswerable, focus == .form else { return .ignored }
        switch true {
        case MacShortcut.leftItem.matches(press):
            move(by: -1)
            return .handled
        case MacShortcut.rightItem.matches(press):
            move(by: 1)
            return .handled
        case MacShortcut.chooseItem.matches(press):
            goOn(from: step)
            return .handled
        default:
            break
        }
        guard let number = MacShortcut.numberedOption(press, command: MacShortcut.answerOption, requiresPlain: true) else {
            return .ignored
        }
        if step.options.indices.contains(number - 1) {
            input.toggle(step.options[number - 1].label, for: step)
            return .handled
        }
        if number == step.options.count + 1, step.allowsCustomAnswer, !step.isFreeTextOnly {
            input.chooseCustomAnswer(for: step)
            focus = .customAnswer(step.id)
            return .handled
        }
        return .ignored
    }

    private func accessibilityTitle(_ step: ConversationQuestionStep, stepper: ConversationQuestionStepper) -> String {
        let question = [step.header, step.text].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: ": ")
        guard stepper.isStepped else { return question }
        return L10n.format("Question %lld of %lld", Int64(stepper.index + 1), Int64(steps.count)) + ", " + question
    }
}

struct ConversationQuestionBand: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let title: String
    let steps: [ConversationQuestionStep]
    @Binding var index: Int
    var waitingBehind = 0

    var body: some View {
        let stepper = ConversationQuestionStepper(steps: steps, index: index)
        HStack(alignment: .center, spacing: ParitySpace.s8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                ConversationRequestBandTitle(symbol: "questionmark.bubble", title: title)
                if let header = stepper.current?.header, !header.isEmpty {
                    Text(verbatim: "·").foregroundStyle(.tertiaryText).accessibilityHidden(true)
                    Text(header)
                        .font(.parity(.control, scale: interfaceScale))
                        .foregroundStyle(.secondaryText)
                        .lineLimit(1)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            ConversationRequestsBehindLabel(count: waitingBehind)
            if stepper.isStepped {
                HStack(spacing: 2) {
                    pagerButton(systemImage: "chevron.left", label: L10n.string("Previous question"),
                                isEnabled: stepper.hasPrevious) { move(by: -1) }
                    Text(L10n.format("Question %lld of %lld", Int64(stepper.index + 1), Int64(steps.count)))
                        .font(.parity(.caption, scale: interfaceScale).monospacedDigit())
                        .foregroundStyle(.secondaryText)
                        .fixedSize()
                    pagerButton(systemImage: "chevron.right", label: L10n.string("Next question"),
                                isEnabled: !stepper.isLast) { move(by: 1) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func move(by offset: Int) {
        var stepper = ConversationQuestionStepper(steps: steps, index: index)
        stepper.move(to: stepper.index + offset)
        index = stepper.index
    }

    private func pagerButton(systemImage: String, label: String, isEnabled: Bool,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 10 * interfaceScale, weight: .semibold))
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(isEnabled ? ParityTheme.text2 : ParityTheme.text2.opacity(0.35))
        .disabled(!isEnabled)
        .parityPointer()
        .help(label)
        .accessibilityLabel(label)
    }
}

struct ConversationRequestBandTitle: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let symbol: String
    let title: String

    var body: some View {
        Image(systemName: symbol)
            .font(.parity(.control, weight: .semibold, scale: interfaceScale))
            .foregroundStyle(ParityTheme.accent)
            .accessibilityHidden(true)
        Text(title)
            .font(.parity(.control, weight: .semibold, scale: interfaceScale))
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(title)
    }
}

struct ConversationQuestionSummary: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let steps: [ConversationQuestionStep]
    let answers: [String: ConversationQuestionAnswer]?

    var body: some View {
        VStack(alignment: .leading, spacing: ParitySpace.s12) {
            ForEach(steps) { step in
                if let preview = step.preview(for: answers?[step.id]) {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: ConversationQuestionPreview.spacing) {
                            questionAndAnswer(step)
                                .frame(width: ConversationQuestionPreview.optionsWidth)
                            ConversationQuestionPreview(markdown: preview)
                                .frame(minWidth: ConversationQuestionPreview.minimumWidth,
                                       idealWidth: ConversationQuestionPreview.minimumWidth, maxWidth: .infinity)
                        }
                        VStack(alignment: .leading, spacing: ParitySpace.s8) {
                            questionAndAnswer(step)
                            ConversationQuestionPreview(markdown: preview)
                        }
                    }
                } else {
                    questionAndAnswer(step)
                }
            }
        }
    }

    private func questionAndAnswer(_ step: ConversationQuestionStep) -> some View {
        VStack(alignment: .leading, spacing: ParitySpace.s4) {
            let question = step.text ?? step.header ?? L10n.string("Question")
            Text(question)
                .font(.parity(.caption, scale: interfaceScale))
                .foregroundStyle(.secondaryText)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .conversationSelectionText(question)
            if let answers {
                let answer = answers[step.id].flatMap { $0.values.isEmpty ? nil : $0 }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: answer == nil ? "minus" : "checkmark")
                        .font(.parity(.caption, weight: .semibold, scale: interfaceScale))
                        .foregroundStyle(answer == nil ? ParityTheme.text2 : ParityTheme.accent)
                        .frame(width: 12 * interfaceScale)
                        .accessibilityHidden(true)
                    if let answer {
                        let text = Self.text(answer, isSecret: step.isSecret)
                        Text(text)
                            .font(.parity(.control, weight: .medium, scale: interfaceScale))
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .conversationSelectionText(text)
                    } else {
                        Text(L10n.string("Not answered"))
                            .font(.parity(.control, scale: interfaceScale))
                            .foregroundStyle(.secondaryText)
                            .conversationSelectionText(L10n.string("Not answered"))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isStaticText)
        .accessibilityLabel(step.text ?? step.header ?? L10n.string("Question"))
        .accessibilityValue(answers.map { answers in
            answers[step.id].flatMap { $0.values.isEmpty ? nil : Self.text($0, isSecret: step.isSecret) }
                ?? L10n.string("Not answered")
        } ?? "")
    }

    static func text(_ answer: ConversationQuestionAnswer, isSecret: Bool) -> String {
        answer.text(isSecret: isSecret)
    }
}

struct ConversationQuestionPreview: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let markdown: String?

    static let optionsWidth: CGFloat = 220
    static let minimumWidth: CGFloat = 280
    static let spacing = ParitySpace.s12

    var body: some View {
        Group {
            if let markdown {
                TranscriptMarkdownText(text: markdown)
            } else {
                Text(L10n.string("No preview"))
                    .font(.parity(.caption, scale: interfaceScale))
                    .foregroundStyle(.tertiaryText)
                    .frame(maxWidth: .infinity, minHeight: 48)
            }
        }
        .padding(ParitySpace.s12)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(ParityTheme.elevated, in: RoundedRectangle(cornerRadius: ParityRadius.row))
        .overlay { RoundedRectangle(cornerRadius: ParityRadius.row).stroke(ParityTheme.separator) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.string("Preview"))
    }
}
