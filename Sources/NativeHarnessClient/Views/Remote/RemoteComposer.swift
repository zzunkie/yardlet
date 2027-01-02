import AppKit
import SwiftUI
import YardletRemote

struct RemoteComposer: View {
    let model: RemoteHostModel
    let taskID: String
    @Bindable var draft: TaskComposerDraft
    var queued: [RemoteItem] = []
    @Binding var editing: RemoteMessageEdit?
    @Binding var queuedEdit: RemoteQueuedEdit?
    @AppStorage(SendShortcut.preferenceKey) private var sendShortcut = SendShortcut.return
    @FocusState private var isFocused: Bool
    @Environment(\.harnessSwitch) private var harnessSwitch
    @State private var isSending = false
    @State private var showsFollowUpMenu = false
    @State private var menu: Menu?
    @State private var commands: [RemoteComposerCommand]?
    @State private var commandSearch = ""
    private var composerState: RemoteComposerState? { model.composerStates[taskID] }
    @State private var mentionIndex = RemoteComposerMentionIndex()

    enum Menu {
        case attachments
        case commands
        case connectors
    }

    private var task: RemoteTask? { model.task(taskID) }
    private var isRunning: Bool { task?.running == true }

    private var hasMessage: Bool {
        !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !draft.attachments.isEmpty || !draft.hostMentions.isEmpty
    }

    private var canSend: Bool { model.looksConnected && !isSending && (queuedEdit == nil ? hasMessage : canSaveQueued) }

    private var canSaveQueued: Bool {
        !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && draft.attachments.isEmpty
    }

    private var hasLostQueuedItem: Bool {
        queuedEdit?.hasLostItem(in: model.conversations[taskID], isConnected: model.isConnected) == true
    }

    private var policy: FollowUpPolicy { model.followUpPolicy(taskID) }

    private var preferred: FollowUpMode { model.preferredFollowUp }

    private var returnMode: FollowUpMode { policy.steers ? preferred : .queue }

    private var options: ComposerSessionOptions? {
        model.railComposerOptions(taskID)
    }

    private var mentionSearch: (@MainActor (String) async -> WorkspaceFileSearchResult)? {
        guard model.offersWorkspaceFiles else { return nil }
        return { await mentionIndex.search($0, model: model, taskID: taskID) }
    }

    var body: some View {
        ComposerEditor(
            draft: draft, placeholder: placeholder,
            accessibilityHint: isRunning ? policy.returnHint(preferred: preferred, keys: sendShortcut)
                : (sendShortcut.sendKeyName.isEmpty ? nil : L10n.format("Press %@ to send", sendShortcut.sendKeyName)),
            metrics: .task(), input: nil, onExternalInput: acceptsAttachments ? { receive($0) } : nil, mentionRoots: [],
            mentionSearch: mentionSearch,
            onInsertMention: { RemoteComposerMentionIndex.insert($0, replacing: $1, into: draft) },
            commands: editorCommands, isCommandMenuOpen: menu == .commands, isMenuOpen: showsFollowUpMenu || menu != nil,
            showsChips: !draft.hostMentions.isEmpty,
            isFocused: $isFocused,
            onSubmit: { send(nil) },
            onAlternateSubmit: isRunning && policy.steers ? { send(preferred.other) } : nil,
            takeSuggestion: takeSuggestion,
            suggestion: !isRunning && draft.text.isEmpty ? draft.nextMessageSuggestion : nil,
            onEscape: { if isRunning, model.isConnected { model.stopTurn(taskID) } },
            onCommandQueryChange: { old, query in
                if old == nil, query != nil { Task { await readCommands() } }
            }
        ) {
            if queuedEdit != nil {
                HStack {
                    Text(L10n.string("Edit message"))
                    Spacer()
                    Button(L10n.string("Cancel")) { cancelQueueEdit() }.buttonStyle(.borderless)
                }.font(.caption).padding(.horizontal, 15).padding(.top, 9)
            }
            if let harnessSwitch {
                HarnessSwitchComposerHeader(services: harnessSwitch)
            }
            if composerState?.queuePaused == true {
                ComposerQueuePausedRow { act("resume") }
            }
            if !queued.isEmpty {
                VStack(spacing: 4) {
                    ForEach(queued, id: \.id) { item in queueRow(item) }
                }
                .padding(.horizontal, 10)
                .padding(.top, 8)
            }
        } chips: {
            RemoteComposerMentionChips(draft: draft)
        } footer: {
            AnyLayout(ControlRowLayout(pinsTrailingActions: true)) {
                inputControls
                actionControls
            }
            .padding(.leading, 10).padding(.trailing, 9).padding(.bottom, 9)
        }
        .shadow(color: .black.opacity(0.05), radius: 10, y: 3)
        .task(id: "\(taskID)|\(model.isConnected)|\(model.taskControls)") {
            await readCommands()
            _ = await model.readComposerState(taskID)
        }
        .task(id: "\(taskID)|\(isRunning)|\(queued.map(\.id).joined(separator: ","))") {
            _ = await model.readComposerState(taskID)
        }
        .onChange(of: composerState?.nextMessageSuggestion, initial: true) { _, suggestion in
            draft.nextMessageSuggestion = draft.text.isEmpty ? suggestion : nil
        }
        .onChange(of: composerState?.notice, initial: true) { previous, notice in
            if let notice { draft.notice = notice } else if draft.notice == previous { draft.notice = nil }
        }
        .onChange(of: isRunning) { _, running in
            if running { draft.nextMessageSuggestion = nil }
        }
        .onChange(of: hasLostQueuedItem, initial: true) { _, hasLost in
            guard hasLost, let edit = queuedEdit else { return }
            queuedEdit = nil
            edit.leaveLostItem(in: draft)
        }
        .onChange(of: editing) { _, edit in
            if edit != nil { isFocused = true }
        }
    }

    private var placeholder: String {
        guard model.looksConnected else { return L10n.format("Waiting for %@…", model.name) }
        if isRunning { return policy.runningPlaceholder(preferred: preferred, keys: sendShortcut) }
        return L10n.format("Ask %@…", task?.harnessName ?? model.name)
    }

    private var acceptsAttachments: Bool {
        queuedEdit == nil && (task?.acceptsImages == true || task?.acceptsFiles == true)
    }

    @ViewBuilder private var inputControls: some View {
        plusButton
        if let options {
            ComposerSessionControls(
                options: options, placement: .leading, isDisabled: !model.looksConnected, registersTaskFocus: false,
                onChoose: choose, onPrepare: prepareSettings,
                onTurnOffPlanMode: options.mode == .planIndicator ? { run("plan-mode", arguments: nil) } : nil)
        }
    }

    private var actionControls: some View {
        HStack(spacing: 7) {
            if let options {
                ComposerSessionControls(options: options, placement: .trailing, isDisabled: !model.looksConnected,
                                        registersTaskFocus: false, onChoose: choose,
                                        prepareModels: { await model.readTaskSettings(taskID, prepare: !$0, modelsOnly: true) },
                                        onPrepare: prepareSettings,
                                        compact: model.railCompact(taskID), shortensModelToFit: true)
            }
            if isSending { ProgressView().controlSize(.small) }
            if isRunning {
                followUpButton
                stopButton
            } else {
                ParityIconButton(systemName: "arrow.up", help: L10n.string("Send"), isProminent: true) { send(nil) }
                    .accessibilityLabel(L10n.string("Send message"))
                    .disabled(!canSend)
            }
        }
    }

    private func choose(_ choice: ComposerSessionChoice) {
        model.chooseTaskSetting(taskID, choice)
    }

    private func prepareSettings() async {
        await model.readTaskSettings(taskID, prepare: true)
    }

    private var plusButton: some View {
        let hasMenu = !(commands ?? []).isEmpty || composerState?.connectorList != nil
        return Button {
            if hasMenu { menu = .attachments } else { chooseFiles() }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondaryText)
                .frame(width: 28, height: 28)
        }
        .buttonStyle(.borderless)
        .parityPointer()
        .disabled(!acceptsAttachments && !hasMenu)
        .accessibilityLabel(hasMenu ? L10n.string("Add files and more") : L10n.string("Add files or photos"))
        .help(hasMenu ? L10n.string("Add files and more") : L10n.string("Add files or photos"))
        .popover(isPresented: Binding(get: { menu != nil }, set: { if !$0 { menu = nil } })) {
            switch menu {
            case .connectors?:
                if let list = composerState?.connectorList {
                    ComposerConnectorsMenu(list: list, onManage: nil,
                        onSwitch: { id, enabled in act("connector", itemID: id.uuidString, value: enabled ? "on" : "off") },
                        onBack: { menu = .attachments }, onDismiss: { menu = nil })
                }
            case .commands?:
                commandsPage
            default:
                ComposerMenuList(
                    entries: ComposerPlusMenu.entries(
                        carriesImages: task?.acceptsImages == true, connectors: composerState?.connectorList,
                        actions: ComposerPlusMenu.Actions(
                            addFiles: acceptsAttachments ? {
                                menu = nil
                                chooseFiles()
                            } : nil,
                            addFolder: nil,
                            openCommands: {
                                commandSearch = ""
                                menu = .commands
                                Task { await readCommands() }
                            },
                            openConnectors: composerState?.connectorList == nil ? nil : { menu = .connectors })),
                    onDismiss: { menu = nil })
            }
        }
    }

    private var commandsPage: some View {
        VStack(alignment: .leading, spacing: 6) {
            ComposerMenuBackHeader(title: L10n.string("Slash commands")) { menu = .attachments }
            TextField(designPrompt: L10n.string("Search commands"), text: $commandSearch)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    if let command = ComposerCommands.matching(listedCommands, query: commandSearch).first { chooseCommand(command) }
                }
                .padding(.horizontal, 3)
            ComposerCommandPicker(commands: listedCommands, query: commandSearch, isLoading: commands == nil,
                                  onSelect: chooseCommand)
        }
        .padding(5)
        .frame(width: 340)
        .onMacShortcutExit { menu = nil }
    }

    private var listedCommands: [ProviderComposerCommand] {
        (commands ?? []).map { command in
            ProviderComposerCommand(name: command.name, description: command.description ?? "",
                                    argumentHint: command.argumentHint ?? "", builtin: true, title: command.title,
                                    group: command.group)
        }
    }

    private var editorCommands: ComposerEditorCommands? {
        guard !(commands ?? []).isEmpty else { return nil }
        return ComposerEditorCommands(commands: listedCommands, choose: chooseCommand)
    }

    private func readCommands() async {
        guard let read = await model.composerCommands(taskID) else { return }
        commands = read
    }

    private func chooseCommand(_ command: ProviderComposerCommand) {
        menu = nil
        guard let remote = commands?.first(where: { $0.name == command.name }) else { return }
        guard remote.runs == true else {
            ComposerFieldEditor.insert(command, into: draft, isFocused: $isFocused)
            return
        }
        guard !isSending else { return }
        if ComposerCommands.query(in: draft.text) != nil { draft.text = "" }
        isFocused = true
        run(remote.name, arguments: nil)
    }

    private func run(_ name: String, arguments: String?) {
        guard !isSending else { return }
        isSending = true
        Task {
            defer { isSending = false }
            _ = await model.runComposerCommand(taskID, name: name, arguments: arguments)
        }
    }

    private func typedCommand(_ text: String) -> (name: String, arguments: String?)? {
        guard text.hasPrefix("/"), let commands else { return nil }
        let first = text.prefix { !$0.isWhitespace }
        let name = String(first.dropFirst())
        guard commands.contains(where: { $0.name == name }) else { return nil }
        let rest = text.dropFirst(first.count).trimmingCharacters(in: .whitespacesAndNewlines)
        return (name, rest.isEmpty ? nil : rest)
    }

    private var followUpButton: some View {
        Button { showsFollowUpMenu = true } label: {
            HStack(spacing: 3) {
                Image(systemName: "text.append")
                if !queued.isEmpty {
                    Text("\(queued.count)").font(.caption2.monospacedDigit())
                }
            }
            .foregroundStyle(.secondaryText)
            .frame(width: 30, height: 30)
            .background(ParityTheme.subtleFill, in: Circle())
        }
        .buttonStyle(.borderless)
        .parityPointer()
        .accessibilityLabel(L10n.string("Queue or steer"))
        .accessibilityHint(policy.returnHint(preferred: preferred, keys: sendShortcut))
        .help(policy.runningPlaceholder(preferred: preferred, keys: sendShortcut))
        .popover(isPresented: $showsFollowUpMenu) {
            VStack(alignment: .leading, spacing: 4) {
                if model.composerExtensions, !queued.isEmpty {
                    Button(composerState?.queuePaused == true ? L10n.string("Resume") : L10n.string("Pause")) {
                        showsFollowUpMenu = false
                        act(composerState?.queuePaused == true ? "resume" : "pause")
                    }.buttonStyle(.borderless)
                }
                Button {
                    showsFollowUpMenu = false
                    send(.queue)
                } label: {
                    ComposerFollowUpMenuRow(title: FollowUpPolicy.afterTurnPhrase, systemImage: "text.append",
                                            key: followUpKey(.queue))
                }
                .buttonStyle(.borderless)
                .parityPointer()
                if let steer = policy.steerPhrase {
                    Button {
                        showsFollowUpMenu = false
                        send(.steer)
                    } label: {
                        ComposerFollowUpMenuRow(title: steer, systemImage: "arrow.turn.up.right", key: followUpKey(.steer))
                    }
                    .buttonStyle(.borderless)
                    .parityPointer()
                }
            }
            .padding(8)
            .frame(minWidth: 150, alignment: .leading)
        }
    }

    private func followUpKey(_ mode: FollowUpMode) -> String {
        mode == returnMode ? sendShortcut.sendSymbol : sendShortcut.alternateSymbol
    }

    private var stopButton: some View {
        Button { model.stopTurn(taskID) } label: {
            Image(systemName: "stop.fill")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(.red, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.borderless)
        .parityPointer()
        .disabled(!model.looksConnected)
        .accessibilityLabel(L10n.string("Stop"))
        .help(L10n.string("Stop"))
    }

    private func queueRow(_ item: RemoteItem) -> some View {
        let index = queued.firstIndex(where: { $0.id == item.id }) ?? 0
        let row = RemoteQueuedRow(item, at: index, of: queued.count, policy: policy, extended: model.composerExtensions)
        return ComposerQueueRow(title: item.text ?? "", failed: row.failed, fromTask: false, chip: row.chip,
            moveUp: { act("moveUp", itemID: item.id) }, moveDown: { act("moveDown", itemID: item.id) },
            retry: row.retries ? { act("retry", itemID: item.id) } : nil,
            sendNow: row.sendsNow ? { model.send(.actOnQueued(taskID: taskID, itemID: item.id, action: .sendNow)) } : nil,
            stopAndSend: row.stopsAndSends ? { model.send(.actOnQueued(taskID: taskID, itemID: item.id, action: .stopAndSend)) } : nil,
            edit: row.edits ? { beginQueueEdit(item) } : nil,
            remove: row.removes ? { model.send(.actOnQueued(taskID: taskID, itemID: item.id, action: .remove)) } : nil)
        .disabled(!model.looksConnected)
    }

    private func beginQueueEdit(_ item: RemoteItem) {
        guard queuedEdit?.itemID != item.id,
              let edit = RemoteQueuedEdit.begin(item, unless: editing, or: queuedEdit, in: draft) else { return }
        queuedEdit = edit
        isFocused = true
    }

    private func cancelQueueEdit() {
        guard let edit = queuedEdit else { return }
        queuedEdit = nil
        edit.cancel(in: draft)
    }

    private func act(_ action: String, itemID: String? = nil, value: String? = nil) {
        Task {
            if let state = await model.actOnComposer(taskID, action: action, itemID: itemID, value: value) {
                model.composerStates[taskID] = state
            }
        }
    }

    private func takeSuggestion() -> Bool {
        guard !isRunning, draft.text.isEmpty, let suggestion = draft.nextMessageSuggestion,
              !suggestion.isEmpty else { return false }
        draft.text = suggestion
        return true
    }

    private func takesOnlyWords() -> Bool {
        guard editing != nil || queuedEdit != nil else { return false }
        draft.refuseAttachment(RemoteMessageEdit.onlyWords)
        return true
    }

    private func receive(_ input: ComposerExternalInput) {
        guard !takesOnlyWords() else { return }
        switch input {
        case let .files(urls):
            RemoteAttachments.addDropped(urls, to: draft)
        case let .image(data, type):
            guard let png = ComposerExternalInput.pngData(data, type: type), let url = RemoteAttachments.write(png) else { return }
            draft.attachments.append(.localImage(url))
        }
    }

    private func chooseFiles() {
        guard !takesOnlyWords() else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = L10n.string("Add")
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { RemoteAttachments.add(url, to: draft) }
    }

    private func send(_ mode: FollowUpMode?) {
        guard canSend else { return }
        let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let edit = queuedEdit {
            let mentions = draft.hostMentions
            let value = RemoteComposerMentionIndex.message(text, mentions: mentions)
            isSending = true
            queuedEdit?.isSending = true
            Task {
                defer { isSending = false }
                let state = await model.actOnComposer(taskID, action: "edit", itemID: edit.itemID, value: value)
                queuedEdit?.isSending = false
                guard let state else {
                    draft.notice = model.refusalForDraft
                    return
                }
                model.composerStates[taskID] = state
                guard queuedEdit?.itemID == edit.itemID else { return }
                queuedEdit = nil
                edit.finish(sent: text, mentions: mentions, in: draft)
            }
            return
        }
        if let editing { return sendEdit(editing, text: text) }
        if draft.attachments.isEmpty, draft.hostMentions.isEmpty, let command = typedCommand(text) {
            isSending = true
            draft.startSending(text)
            Task {
                defer { isSending = false }
                guard await model.runComposerCommand(taskID, name: command.name, arguments: command.arguments) else {
                    draft.notice = model.refusalForDraft
                    return
                }
                draft.text = draft.unsentText()
                draft.notice = nil
            }
            return
        }
        let attachments = draft.attachments
        let hostMentions = draft.hostMentions
        let messageID = draft.messageID()
        let message = RemoteComposerMentionIndex.message(text, mentions: hostMentions)
        let followUp = mode.flatMap { RemoteFollowUpMode(rawValue: $0.rawValue) }
        let sending = RemoteFileSending(draft: draft, messageID: messageID) { model.isShowingTask(taskID) }
        isSending = true
        draft.startSending(text)
        Task {
            defer { isSending = false }
            guard let parts = await RemoteAttachments.prepare(attachments, for: model, acceptsImages: task?.acceptsImages == true,
                                                             acceptsFiles: task?.acceptsFiles == true, sending: sending) else { return }
            let sent = await model.sendMessage(.sendMessage(taskID: taskID, text: message, images: parts.images, followUp: followUp,
                                                            files: parts.files, clientMessageID: messageID),
                                               press: sending.press) { sending.goesOnAfterLoss }
            guard sent else {
                if !attachments.isEmpty, sending.tellUnanswered(by: model) { return }
                draft.notice = model.refusalForDraft
                return
            }
            draft.text = draft.unsentText()
            draft.attachments.removeAll { attachments.contains($0) }
            draft.hostMentions.removeAll { hostMentions.contains($0) }
            draft.notice = nil
            RemoteAttachments.discard(attachments)
        }
    }

    private func sendEdit(_ edit: RemoteMessageEdit, text: String) {
        let mentions = draft.hostMentions
        let message = RemoteComposerMentionIndex.message(text, mentions: mentions)
        guard !message.isEmpty else { return }
        isSending = true
        Task {
            defer { isSending = false }
            guard await model.editMessage(taskID, turnID: edit.turnID, text: message) else {
                draft.notice = model.refusalForDraft
                return
            }
            guard editing == edit else { return }
            editing = nil
            edit.finish(sent: text, mentions: mentions, in: draft)
        }
    }
}
