import SwiftUI

struct NewTaskHarnessControl<Items: View>: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let harness: HarnessKind?
    @ViewBuilder let items: () -> Items

    var body: some View {
        Menu { items() } label: {
            HStack(spacing: 5) {
                if let harness {
                    HarnessIdentityLabel(harness: harness)
                } else {
                    Label(L10n.string("Choose harness"), systemImage: "square.stack.3d.up")
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 8 * interfaceScale, weight: .semibold))
            }
            .font(.system(size: 13 * interfaceScale, weight: .medium))
            .padding(.horizontal, 7)
            .frame(height: 24 * interfaceScale)
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .parityPointer()
        .layoutPriority(1)
        .help(harness?.displayName ?? L10n.string("No available harnesses"))
        .accessibilityLabel(L10n.string("Harness"))
        .accessibilityValue(harness?.displayName ?? L10n.string("No available harnesses"))
        .fixedSize(horizontal: true, vertical: false)
    }
}

struct NewTaskComposerControlRow<Primary: View, Secondary: View, Trailing: View>: View {
    @ViewBuilder let primary: () -> Primary
    @ViewBuilder let secondary: () -> Secondary
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        ControlRowLayout(pinsTrailingActions: true) {
            ControlRowLayout { primary() }
            ControlRowLayout { secondary() }
            HStack(spacing: 7) { trailing() }
        }
        .padding(.leading, 11)
        .padding(.trailing, 10)
        .padding(.bottom, 9)
    }
}

struct NewTaskStartControl: View {
    let canStart: Bool
    let isStarting: Bool
    let commandMenuOpen: Bool
    let onStart: () -> Void

    var body: some View {
        if isStarting { ProgressView().controlSize(.small) }
        ParityIconButton(systemName: "arrow.up", help: L10n.string(isStarting ? "Starting task…" : "Start task"),
                         isProminent: true, shortcut: ComposerShortcut.start, action: onStart)
            .disabled(!canStart || commandMenuOpen)
            .keyboardShortcut(ComposerShortcut.start)
    }
}
