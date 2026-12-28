import SwiftUI

struct TranscriptTerminalRun: Equatable {
    var run: (@MainActor (String) -> Void)?

    static func == (lhs: Self, rhs: Self) -> Bool {
        (lhs.run == nil) == (rhs.run == nil)
    }
}

private struct TranscriptTerminalRunKey: EnvironmentKey {
    static let defaultValue = TranscriptTerminalRun()
}

extension EnvironmentValues {
    var transcriptTerminalRun: TranscriptTerminalRun {
        get { self[TranscriptTerminalRunKey.self] }
        set { self[TranscriptTerminalRunKey.self] = newValue }
    }
}

struct TranscriptRunInTerminalButton: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    var detail: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(L10n.string("Run in terminal"), systemImage: "apple.terminal")
        }
        .buttonStyle(.borderless)
        .parityPointer()
        .font(.yardlet(.caption, scale: interfaceScale))
        .foregroundStyle(ConversationDesign.secondary)
        .accessibilityLabel(L10n.string("Run in terminal"))
        .accessibilityValue(detail ?? "")
        .help(L10n.string("Run in terminal"))
    }
}
