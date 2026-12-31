import AppKit
import SwiftUI

struct BotSayComposer: View {
    let name: String
    @Binding var text: String
    let send: () -> Void
    @FocusState private var isFocused: Bool
    @Environment(\.yardletInterfaceScale) private var scale

    private var hasWords: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        HStack(alignment: .bottom, spacing: 6) {
            DesignIconButton(systemName: "plus", help: L10n.string("Add files"), size: 30, action: addFiles)
            TextField(L10n.format("Talk to %@", name), text: $text,
                      prompt: Text(L10n.format("Talk to %@", name)).foregroundStyle(ParityTheme.text2), axis: .vertical)
                .textFieldStyle(.plain)
                .font(.parity(.body, scale: scale))
                .foregroundStyle(ParityTheme.text)
                .lineLimit(1...8)
                .focused($isFocused)
                .onSubmit(submit)
                .padding(.bottom, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
            DesignIconButton(systemName: "arrow.up", help: L10n.string("Send"), isProminent: hasWords, size: 30,
                             shortcut: hasWords ? MacShortcut.confirmBotCard.binding : nil, action: submit)
                .keyboardShortcut(hasWords ? MacShortcut.confirmBotCard.binding : nil)
                .disabled(!hasWords)
        }
        .padding(10)
        .designFloating()
        .onAppear { isFocused = true }
    }

    private func submit() {
        if hasWords { send() }
    }

    private func addFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK else { return }
        let paths = panel.urls.map(\.nativePath).joined(separator: "\n")
        text = text.isEmpty ? paths : text + "\n" + paths
        isFocused = true
    }
}
