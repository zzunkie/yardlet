import SwiftUI

struct BotStartView: View {
    let center: BotCenter
    @State private var sentence = ""
    @FocusState private var isFocused: Bool
    @Environment(\.yardletInterfaceScale) private var scale

    private var canSend: Bool {
        !sentence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !center.isFilling
            && center.services.filler != nil && !center.agents.isEmpty
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                Text(L10n.string("What should it do?"))
                    .font(.parity(.title, scale: scale))
                    .foregroundStyle(ParityTheme.text)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                VStack(alignment: .leading, spacing: 10) {
                    composer
                    if let problem = center.fillProblem {
                        Text(problem)
                            .font(.parity(.caption, scale: scale))
                            .foregroundStyle(ParityTheme.statusBad)
                            .padding(.horizontal, 6)
                    }
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 260 * scale), spacing: 12)], spacing: 12) {
                    ForEach(BotTemplate.allCases, id: \.self) { template in
                        BotStartCard(title: template.title, detail: template.detail) {
                            BotFaceView(source: .creature(template.look), size: 34)
                        } action: { center.useTemplate(template) }
                    }
                    BotStartCard(title: L10n.string("Fill in directly"), detail: L10n.string("Start from an empty form")) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 16 * scale, weight: .medium))
                            .foregroundStyle(ParityTheme.text)
                    } action: { center.fillInDirectly() }
                }
            }
            .frame(maxWidth: DesignMetrics.column)
            .padding(.horizontal, 28)
            .padding(.vertical, 40)
            .frame(maxWidth: .infinity)
            .containerRelativeFrame(.vertical, alignment: .center) { length, _ in length }
        }
        .scrollBounceBehavior(.basedOnSize)
        .onAppear { isFocused = true }
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 6) {
            TextField(L10n.string("Describe the job the way you'd say it"), text: $sentence,
                      prompt: Text(L10n.string("Describe the job the way you'd say it")).foregroundStyle(ParityTheme.text2),
                      axis: .vertical)
                .textFieldStyle(.plain)
                .font(.parity(.body, scale: scale))
                .foregroundStyle(ParityTheme.text)
                .lineLimit(2...6)
                .focused($isFocused)
                .disabled(center.isFilling)
                .onSubmit(send)
                .padding(.horizontal, 5)
                .padding(.top, 3)
                .frame(minHeight: 66 * scale, alignment: .topLeading)
            if center.isFilling {
                DesignSpinner(size: 14, label: L10n.string("Filling this in…"))
                    .frame(width: 30 * scale, height: 30 * scale)
            } else {
                DesignIconButton(systemName: "arrow.up", help: L10n.string("Fill in from this"), isProminent: canSend,
                                 size: 30, action: send)
                    .disabled(!canSend)
            }
        }
        .padding(.leading, 11)
        .padding(.trailing, 10)
        .padding(.top, 12)
        .padding(.bottom, 10)
        .designFloating()
    }

    private func send() {
        guard canSend else { return }
        center.fill(from: sentence)
    }
}

private struct BotStartCard<Icon: View>: View {
    let title: String
    let detail: String
    @ViewBuilder let icon: () -> Icon
    let action: () -> Void
    @State private var isHovering = false
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 12) {
                icon().frame(width: 36 * scale, height: 36 * scale)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.parity(.control, weight: .semibold, scale: scale))
                        .foregroundStyle(ParityTheme.text)
                    Text(detail)
                        .font(.parity(.control, scale: scale))
                        .foregroundStyle(ParityTheme.text2)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(isHovering ? ParityTheme.fillHover : ParityTheme.well,
                        in: RoundedRectangle(cornerRadius: ParityRadius.surface, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: ParityRadius.surface, style: .continuous))
        }
        .buttonStyle(.plain)
        .parityPointer()
        .onHover { isHovering = $0 }
        .designFocusRing(in: RoundedRectangle(cornerRadius: ParityRadius.surface, style: .continuous))
    }
}
