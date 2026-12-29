import SwiftUI

struct NoteRevisionCard: View {
    let revision: NoteRevision
    let onKeep: () -> Void
    let onReplace: () -> Void
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(Text(revision.lead))\(Text(revision.original).strikethrough().foregroundStyle(ParityTheme.text2)) \(Text(revision.replacement).foregroundStyle(ParityTheme.statusSuccess))\(Text(revision.trail))")
                .font(.parityWriting(.body, scale: scale))
                .lineSpacing(7 * scale)
                .foregroundStyle(ParityTheme.text)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(L10n.format("Suggested change: %@ becomes %@", revision.original, revision.replacement))
            HStack(spacing: 8) {
                Text(revision.summary.isEmpty ? L10n.string("Suggested revision") : revision.summary)
                    .font(.parity(.caption, scale: scale))
                    .foregroundStyle(ParityTheme.text2)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Button(L10n.string("Keep as is"), action: onKeep)
                    .designButton(.quiet, height: DesignMetrics.small)
                    .keyboardShortcut(MacShortcut.dismiss.binding)
                Button(L10n.string("Replace"), action: onReplace)
                    .designButton(.primary, height: DesignMetrics.small)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 13)
        .padding(.bottom, 11)
        .background(ParityTheme.card, in: RoundedRectangle(cornerRadius: ParityRadius.surface, style: .continuous))
        .accessibilityElement(children: .contain)
    }
}

struct NoteAskBar: View {
    @Binding var request: String
    let hasSelection: Bool
    let asking: NoteBook.Asking
    let harness: HarnessDescriptor?
    let modelTitle: String?
    let onSend: () -> Void
    let onDismissFailure: () -> Void
    @FocusState private var isFocused: Bool
    @Environment(\.yardletInterfaceScale) private var scale

    private var isAsking: Bool { if case .asking = asking { true } else { false } }

    private var prompt: String {
        if isAsking { return L10n.string("Revising the selection…") }
        return L10n.string(hasSelection ? "Ask to revise the selection" : "Ask about this note")
    }

    var body: some View {
        VStack(spacing: 8) {
            if case let .failed(message) = asking {
                HStack(spacing: 8) {
                    Text(message)
                        .font(.parity(.caption, scale: scale))
                        .foregroundStyle(ParityTheme.statusBad)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    DesignIconButton(systemName: "xmark", help: L10n.string("Dismiss"), size: 24, action: onDismissFailure)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .designFloating(16)
            }
            HStack(spacing: 4) {
                TextField(prompt, text: $request, prompt: Text(prompt).foregroundStyle(ParityTheme.text2))
                    .textFieldStyle(.plain)
                    .font(.parity(.body, scale: scale))
                    .foregroundStyle(ParityTheme.text)
                    .focused($isFocused)
                    .disabled(isAsking)
                    .onSubmit(onSend)
                    .padding(.leading, 6)
                    .accessibilityLabel(prompt)
                if let harness, !hasSelection {
                    HStack(spacing: 6) {
                        HarnessLogoView(descriptor: harness, size: 16 * scale)
                        Text(modelTitle ?? harness.displayName)
                            .font(.parity(.control, weight: .medium, scale: scale))
                            .foregroundStyle(ParityTheme.text)
                            .lineLimit(1)
                    }
                    .fixedSize()
                    .padding(.horizontal, 8)
                    .accessibilityElement(children: .combine)
                }
                if isAsking {
                    DesignSpinner(size: 14, label: L10n.string("Revising the selection…"))
                        .frame(width: 30 * scale, height: 30 * scale)
                } else {
                    DesignIconButton(systemName: "arrow.up", help: L10n.string(hasSelection ? "Revise" : "Start a task"),
                                     isProminent: request.hasWords || hasSelection, size: 30, action: onSend)
                        .disabled(!hasSelection && !request.hasWords)
                }
            }
            .padding(.leading, 12)
            .padding(.trailing, 10)
            .frame(height: 50 * scale)
            .designFloating(25 * scale)
        }
        .frame(maxWidth: 652)
        .padding(.horizontal, 14)
        .padding(.bottom, 14)
    }
}
