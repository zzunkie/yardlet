import AppKit
import SwiftUI

struct BotSayComposer: View {
    let name: String
    @Binding var text: String
    var center: BotCenter?
    var botID: String?
    let send: () -> Void
    @FocusState private var isFocused: Bool
    @State private var fileMentions = ComposerFileMentionSearch()
    @State private var highlight = 0
    @State private var dismissedText: String?
    @Environment(\.yardletInterfaceScale) private var scale

    private var hasWords: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var owner: BotParty? {
        guard NewDesign.isOn, let center, let botID else { return nil }
        return center.botParty(botID)
    }

    private var mention: ComposerMentionToken? {
        guard owner != nil, isFocused, dismissedText != text else { return nil }
        return ComposerMentions.token(in: text, caret: nil as Int?)
    }

    private var folders: [URL] {
        guard let center, let botID, let folder = center.mentionFolder(botID) else { return [] }
        return [folder]
    }

    private var choices: ComposerMentionChoices {
        guard let center, let owner, let mention else { return ComposerMentionChoices(parties: [], fileCount: 0) }
        let all = center.callParties(in: owner)
        let parties = ComposerMentionParties.matching(
            ComposerMentionParties.available(all, text: text, typing: mention), query: mention.query)
        let count = parties.count + fileMentions.matches.count
        return ComposerMentionChoices(parties: parties, fileCount: fileMentions.matches.count,
                                      highlight: min(highlight, max(0, count - 1)),
                                      isFull: ComposerMentionParties.isFull(all, text: text, typing: mention))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let mention, !(choices.parties.isEmpty && folders.isEmpty && !choices.showsFullNote) {
                ComposerMentionMenu(choices: choices, search: fileMentions, center: center, showsFiles: !folders.isEmpty,
                                    onParty: { insert($0, replacing: mention) },
                                    onFile: { insert($0, replacing: mention) })
                Divider()
            }
            field
        }
        .padding(10)
        .designFloating()
        .onAppear { isFocused = true }
        .onChange(of: mention?.query, initial: true) { _, query in
            highlight = 0
            fileMentions.update(query: query, roots: folders)
        }
    }

    private var field: some View {
        HStack(alignment: .bottom, spacing: 6) {
            DesignIconButton(systemName: "plus", help: L10n.string("Add files"), size: 30, action: addFiles)
            TextField(L10n.format("Talk to %@", name), text: $text,
                      prompt: Text(L10n.format("Talk to %@", name)).foregroundStyle(ParityTheme.text2), axis: .vertical)
                .textFieldStyle(.plain)
                .font(.parity(.body, scale: scale))
                .foregroundStyle(ParityTheme.text)
                .tint(NewDesign.isOn ? ParityTheme.text : nil)
                .lineLimit(1...8)
                .focused($isFocused)
                .onKeyPress(.upArrow) { move(by: -1) }
                .onKeyPress(.downArrow) { move(by: 1) }
                .onKeyPress(.tab) { take() }
                .onKeyPress(.return) { take() }
                .onKeyPress(.escape) { dismiss() }
                .onSubmit(submit)
                .padding(.bottom, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
            DesignIconButton(systemName: "arrow.up", help: L10n.string("Send"), isProminent: hasWords, size: 30,
                             shortcut: hasWords ? MacShortcut.confirmBotCard.binding : nil, action: submit)
                .keyboardShortcut(hasWords ? MacShortcut.confirmBotCard.binding : nil)
                .disabled(!hasWords)
        }
    }

    private func move(by offset: Int) -> KeyPress.Result {
        guard mention != nil else { return .ignored }
        var moved = choices
        guard moved.count > 0 else { return .ignored }
        moved.move(by: offset)
        highlight = moved.highlight
        if let file = moved.fileHighlight { fileMentions.highlight(at: file) }
        return .handled
    }

    private func take() -> KeyPress.Result {
        guard let mention else { return .ignored }
        let current = choices
        if let party = current.highlightedParty {
            insert(party, replacing: mention)
            return .handled
        }
        if current.fileHighlight != nil, let match = fileMentions.highlightedMatch {
            insert(match, replacing: mention)
            return .handled
        }
        return .ignored
    }

    private func dismiss() -> KeyPress.Result {
        guard mention != nil else { return .ignored }
        dismissedText = text
        return .handled
    }

    private func insert(_ party: BotParty, replacing token: ComposerMentionToken) {
        guard let edit = ComposerMentionParties.replacing(token, with: party, in: text) else { return }
        finish(edit.text)
    }

    private func insert(_ match: WorkspaceFileMatch, replacing token: ComposerMentionToken) {
        let value = text as NSString
        let range = NSRange(location: token.location, length: token.length)
        guard NSMaxRange(range) <= value.length else { return }
        finish(value.replacingCharacters(in: range, with: match.url.nativePath + " "))
    }

    private func finish(_ edited: String) {
        text = edited
        dismissedText = edited
        highlight = 0
        fileMentions.reset()
        isFocused = true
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
