import AppKit
import SwiftUI

@MainActor
enum TranscriptClipboard {
    static let pasteboard: NSPasteboard = NSClassFromString("XCTestCase") == nil
        ? .general : NSPasteboard(name: NSPasteboard.Name("Yardlet.tests.\(ProcessInfo.processInfo.processIdentifier)"))

    @discardableResult
    static func copy(_ payload: String?, to pasteboard: NSPasteboard = TranscriptClipboard.pasteboard) -> Bool {
        guard let payload else { return false }
        pasteboard.clearContents()
        return pasteboard.setString(payload, forType: .string)
    }
}

struct TranscriptCopyButton: View {
    let title: String
    var detail: String? = nil
    let payload: () -> String?
    @State private var feedback: Bool?
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        Button {
            feedback = TranscriptClipboard.copy(payload())
        } label: {
            Label(
                feedback == true ? L10n.string("Copied") : title,
                systemImage: feedback == true ? "checkmark" : "doc.on.doc"
            )
        }
        .buttonStyle(.borderless)
        .parityPointer()
        .font(.yardlet(.caption, scale: interfaceScale))
        .foregroundStyle(ConversationDesign.secondary)
        .accessibilityLabel(title)
        .accessibilityValue(feedback.map { L10n.string($0 ? "Copied" : "Copy failed") } ?? detail ?? "")
        .help(feedback == false ? L10n.string("Copy failed") : title)
        .task(id: feedback) {
            guard feedback != nil else { return }
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            feedback = nil
        }
    }
}
