import SwiftUI

extension EnvironmentValues {
    @Entry var designQuestionInHeader = false
}

struct DesignQuestionOptionRow: View {
    let option: PermissionQuestionOption
    let number: Int
    let allowsMany: Bool
    let isSelected: Bool
    let isAnswerable: Bool
    var isRecommended = false
    let toggle: () -> Void

    @State private var isHovering = false
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: ParitySpace.s12) {
                DesignQuestionMark(allowsMany: allowsMany, isOn: isSelected)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(option.label)
                            .font(.parity(.control, weight: .medium, scale: interfaceScale))
                            .foregroundStyle(ParityTheme.text)
                            .fixedSize(horizontal: false, vertical: true)
                        if isRecommended {
                            Text(L10n.string("Recommended"))
                                .font(.parity(.caption, weight: .medium, scale: interfaceScale))
                                .foregroundStyle(ParityTheme.text2)
                        }
                    }
                    if let description = option.description, !description.isEmpty {
                        Text(description)
                            .font(.parity(.caption, scale: interfaceScale))
                            .foregroundStyle(ParityTheme.text2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: ParitySpace.s8)
                if isAnswerable, number <= 9 {
                    Text(verbatim: "\(number)")
                        .font(.parity(.caption, weight: .medium, scale: interfaceScale).monospacedDigit())
                        .foregroundStyle(ParityTheme.text2)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, ParitySpace.s12)
            .padding(.vertical, 8)
            .frame(minHeight: (option.description?.isEmpty == false ? DesignRequestMetrics.detailOption
                               : DesignRequestMetrics.option) * interfaceScale)
            .background(fill, in: RoundedRectangle(cornerRadius: DesignRequestMetrics.optionRadius, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .parityPointer()
        .onHover { isHovering = $0 }
        .disabled(!isAnswerable)
        .accessibilityLabel(isRecommended ? option.label + ", " + L10n.string("Recommended") : option.label)
        .accessibilityValue(option.description ?? "")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var fill: Color {
        isSelected ? ParityTheme.selectedFill : isHovering && isAnswerable ? ParityTheme.hoverFill : .clear
    }
}

struct DesignQuestionMark: View {
    let allowsMany: Bool
    let isOn: Bool
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        if allowsMany {
            RoundedRectangle(cornerRadius: DesignMarkMetrics.checkRadius, style: .continuous)
                .fill(isOn ? ParityTheme.primaryActionFill : .clear)
                .overlay {
                    if isOn {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10 * interfaceScale, weight: .bold))
                            .foregroundStyle(ParityTheme.primaryActionForeground)
                    } else {
                        RoundedRectangle(cornerRadius: DesignMarkMetrics.checkRadius, style: .continuous)
                            .strokeBorder(ParityTheme.strongSeparator, lineWidth: DesignMarkMetrics.border)
                    }
                }
                .frame(width: DesignMarkMetrics.size * interfaceScale, height: DesignMarkMetrics.size * interfaceScale)
                .accessibilityHidden(true)
        } else {
            DesignRadioMark(isOn: isOn)
        }
    }
}

struct DesignQuestionFooter<Buttons: View>: View {
    let stepper: ConversationQuestionStepper
    let allowsMany: Bool
    var goBack: (() -> Void)?
    @ViewBuilder let buttons: () -> Buttons

    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.designQuestionInHeader) private var questionInHeader

    private var note: String? {
        var parts: [String] = []
        if stepper.isStepped, questionInHeader {
            parts.append(L10n.format("Question %lld of %lld", Int64(stepper.index + 1), Int64(stepper.steps.count)))
        }
        if allowsMany { parts.append(L10n.string("Choose one or more")) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: ParitySpace.s8) {
            if let note {
                Text(note)
                    .font(.parity(.caption, scale: interfaceScale))
                    .foregroundStyle(ParityTheme.text2)
                    .lineLimit(1)
                    .layoutPriority(-1)
            }
            Spacer(minLength: ParitySpace.s8)
            if let goBack {
                Button(L10n.string("Back"), action: goBack)
                    .designButton(.quiet)
            }
            buttons()
        }
    }
}
