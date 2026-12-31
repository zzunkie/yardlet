import AppKit
import SwiftUI

@MainActor
struct ComposerEditorCommands {
    var commands: [ProviderComposerCommand]
    var isLoading = false
    var error: String?
    var neverText: Set<String> = []
    var choose: (ProviderComposerCommand) -> Void
    var textEdited: () -> Void = {}
}

struct ComposerEditorMetrics: Equatable {
    var chipsTop: CGFloat
    var text: EdgeInsets
    var lineLimit: ClosedRange<Int>
    var minTextHeight: CGFloat?
    var noticeBottom: CGFloat

    static func task(chipsTop: CGFloat = 9) -> Self {
        Self(chipsTop: chipsTop, text: EdgeInsets(top: 12, leading: 15, bottom: 6, trailing: 15),
             lineLimit: 2...8, minTextHeight: 40, noticeBottom: 8)
    }

    static let newTask = Self(chipsTop: 10, text: EdgeInsets(top: 16, leading: 16, bottom: 12, trailing: 16),
                              lineLimit: 2...10, minTextHeight: nil, noticeBottom: 10)
}

struct ComposerEditor<Draft: ComposerDraftEditing, Header: View, Chips: View, Footer: View>: View {
    @Bindable var draft: Draft
    let placeholder: String
    let accessibilityHint: String?
    let metrics: ComposerEditorMetrics
    let input: HarnessComposerInputPolicy?
    let onExternalInput: ((ComposerExternalInput) -> Void)?
    let mentionRoots: [URL]
    let mentionSearch: (@MainActor (String) async -> WorkspaceFileSearchResult)?
    let onInsertMention: ((WorkspaceFileMatch, ComposerMentionToken) -> ComposerMentionEdit?)?
    let mentionParties: (@MainActor () -> [BotParty])?
    let mentionCenter: BotCenter?
    let commands: ComposerEditorCommands?
    let bashModeAvailable: Bool
    let isCommandMenuOpen: Bool
    let isMenuOpen: Bool
    let showsChips: Bool
    let isFocused: FocusState<Bool>.Binding
    let onSubmit: () -> Void
    let onAlternateSubmit: (() -> Void)?
    let takeSuggestion: (() -> Bool)?
    let suggestion: String?
    let onEscape: () -> Void
    let onTab: (() -> Bool)?
    let onCommandQueryChange: (_ old: String?, _ new: String?) -> Void
    let header: Header
    let chips: Chips
    let footer: Footer

    init(
        draft: Draft,
        placeholder: String,
        accessibilityHint: String? = nil,
        metrics: ComposerEditorMetrics,
        input: HarnessComposerInputPolicy?,
        onExternalInput: ((ComposerExternalInput) -> Void)? = nil,
        mentionRoots: [URL],
        mentionSearch: (@MainActor (String) async -> WorkspaceFileSearchResult)? = nil,
        onInsertMention: ((WorkspaceFileMatch, ComposerMentionToken) -> ComposerMentionEdit?)? = nil,
        mentionParties: (@MainActor () -> [BotParty])? = nil,
        mentionCenter: BotCenter? = nil,
        commands: ComposerEditorCommands?,
        bashModeAvailable: Bool = false,
        isCommandMenuOpen: Bool,
        isMenuOpen: Bool,
        showsChips: Bool = false,
        isFocused: FocusState<Bool>.Binding,
        onSubmit: @escaping () -> Void,
        onAlternateSubmit: (() -> Void)? = nil,
        takeSuggestion: (() -> Bool)? = nil,
        suggestion: String? = nil,
        onEscape: @escaping () -> Void = {},
        onTab: (() -> Bool)? = nil,
        onCommandQueryChange: @escaping (_ old: String?, _ new: String?) -> Void = { _, _ in },
        @ViewBuilder header: () -> Header,
        @ViewBuilder chips: () -> Chips,
        @ViewBuilder footer: () -> Footer
    ) {
        _draft = Bindable(draft)
        self.placeholder = placeholder
        self.accessibilityHint = accessibilityHint
        self.metrics = metrics
        self.input = input
        self.onExternalInput = onExternalInput
        self.mentionRoots = mentionRoots
        self.mentionSearch = mentionSearch
        self.onInsertMention = onInsertMention
        self.mentionParties = mentionParties
        self.mentionCenter = mentionCenter
        self.commands = commands
        self.bashModeAvailable = bashModeAvailable
        self.isCommandMenuOpen = isCommandMenuOpen
        self.isMenuOpen = isMenuOpen
        self.showsChips = showsChips
        self.isFocused = isFocused
        self.onSubmit = onSubmit
        self.onAlternateSubmit = onAlternateSubmit
        self.takeSuggestion = takeSuggestion
        self.suggestion = suggestion
        self.onEscape = onEscape
        self.onTab = onTab
        self.onCommandQueryChange = onCommandQueryChange
        self.header = header()
        self.chips = chips()
        self.footer = footer()
    }

    @Environment(\.yardletColorTheme) private var theme
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.yardletCodeFont) private var codeFont
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.taskKeyboardFocus) private var keyboardFocus
    @Environment(\.splitPaneEmphasis) private var paneEmphasis
    @Environment(\.activateSplitPane) private var activatePane
    @AppStorage(SendShortcut.preferenceKey) private var sendShortcut = SendShortcut.return
    @State private var commandHighlight = 0
    @State private var dismissedCommandText: String?
    @State private var fileMentions = ComposerFileMentionSearch()
    @State private var promptCaret: ComposerCaret?
    @State private var dismissedMentionText: String?
    @State private var partyHighlight = 0
    @State private var isDropTargeted = false
    @State private var fieldContext = ComposerFieldContext()

    private var isBashMode: Bool {
        bashModeAvailable && draft.isBashMode
    }

    private var externalInput: ((ComposerExternalInput) -> Void)? {
        if let onExternalInput { return onExternalInput }
        guard let input, input.showsMentionControl else { return nil }
        return { [draft] in draft.receive($0, policy: input) }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if !draft.attachments.isEmpty || showsChips {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Array(draft.attachments.enumerated()), id: \.offset) { index, input in
                            ComposerInputChip(input: input, window: fieldContext.window,
                                              onMarkedUp: { draft.replaceAttachment(at: index, withMarkedUp: $0) }) {
                                draft.removeAttachment(at: index)
                            }
                        }
                        chips
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, metrics.chipsTop)
                }
            }
            if let query = typedCommandQuery, let commands {
                ComposerCommandPicker(
                    commands: commands.commands, query: query, isLoading: commands.isLoading,
                    error: commands.error, highlightedIndex: commandHighlight, onSelect: commands.choose
                )
                .padding(.horizontal, 10).padding(.top, 8)
            } else if let mention = typedMention, mentionParties != nil {
                ComposerMentionMenu(choices: mentionChoices, search: fileMentions, center: mentionCenter,
                                    showsFiles: mentionSearch != nil || !mentionRoots.isEmpty,
                                    showsRoot: mentionRoots.count > 1,
                                    onParty: { insertParty($0, replacing: mention) },
                                    onFile: { insertMention($0, replacing: mention) })
                    .padding(.horizontal, 10).padding(.top, 8)
            } else if let mention = typedMention {
                ComposerFileMentionPicker(search: fileMentions, showsRoot: mentionRoots.count > 1) {
                    insertMention($0, replacing: mention)
                }
                .padding(.horizontal, 10).padding(.top, 8)
            }
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                if isBashMode {
                    Text(verbatim: "bash")
                        .font(.yardlet(.caption, scale: interfaceScale).weight(.semibold))
                        .foregroundStyle(ParityTheme.accentText)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(ParityTheme.accent.opacity(0.12), in: Capsule())
                        .lineLimit(1)
                        .help(L10n.string("Run as a shell command"))
                        .accessibilityHidden(true)
                }
                textField
            }
            .padding(metrics.text)

            if let notice = draft.notice {
                Text(notice)
                    .font(.yardlet(.caption, scale: interfaceScale))
                    .foregroundStyle(.warningTint)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, metrics.text.leading)
                    .padding(.bottom, metrics.noticeBottom)
            }

            footer
        }
        .modifier(ComposerEditorSurface(isFocused: isFocused.wrappedValue, isBashMode: isBashMode, emphasis: paneEmphasis))
        .overlay {
            if let receive = externalInput {
                ComposerExternalInputTarget(
                    isTargeted: $isDropTargeted, onInput: receive,
                    onDeleteInEmptyText: bashModeAvailable ? { isBashMode && draft.leaveBashMode() } : nil)
                    .accessibilityHidden(true)
            }
        }
        .overlay { if isDropTargeted { ComposerDropHighlight() } }
        .background { ComposerWindowProbe(context: fieldContext).accessibilityHidden(true) }
        .onChange(of: typedMention?.query, initial: true) { _, query in
            partyHighlight = 0
            fileMentions.update(query: query, roots: mentionRoots, search: mentionSearch)
        }
        .onChange(of: isFocused.wrappedValue) { _, focused in
            if focused { activatePane?() }
        }
        .onChange(of: typedCommandQuery) { old, query in
            commandHighlight = 0
            onCommandQueryChange(old, query)
        }
        .onChange(of: draft.text) { previous, text in
            if bashModeAvailable, !isBashMode, isFocused.wrappedValue, previous.isEmpty, text == "!" {
                DispatchQueue.main.async {
                    guard isFocused.wrappedValue, draft.text == text else { return }
                    draft.enterBashModeIfTyped(after: previous)
                }
                return
            }
            if dismissedCommandText != text { dismissedCommandText = nil }
            if dismissedMentionText != text { dismissedMentionText = nil }
            if typedCommandQuery != nil { commands?.textEdited() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSTextView.didChangeSelectionNotification)) { notification in
            guard isFocused.wrappedValue, let editor = notification.object as? NSTextView,
                  NSApp.keyWindow?.firstResponder === editor,
                  editor.isEditable, !editor.hasMarkedText() else { return }
            let range = editor.selectedRange(), text = editor.string
            promptCaret = ComposerCaret(text: text, selection: range)
            let draft = draft
            draft.rememberSelection(range, in: text)
            DispatchQueue.main.async { draft.rememberSelection(range, in: text) }
        }
        .onChange(of: keyboardFocus?.request) { _, request in
            guard let request, request.target != .chat, isFocused.wrappedValue,
                  let editor = ComposerFieldEditor.focused else { return }
            draft.rememberSelection(editor.selectedRange(), in: editor.string)
        }
        .task(id: keyboardFocus?.request) {
            guard let request = keyboardFocus?.request, request.target == .chat else { return }
            let text = draft.text
            let selection = draft.selection.map { NSRange($0, in: text) }
            await Task.yield()
            guard !Task.isCancelled, keyboardFocus?.request == request else { return }
            isFocused.wrappedValue = true
            await Task.yield()
            guard !Task.isCancelled, keyboardFocus?.request == request else { return }
            if let editor = ComposerFieldEditor.focused, editor.string.utf16.elementsEqual(draft.text.utf16) {
                let range = draft.text.utf16.elementsEqual(text.utf16)
                    ? selection ?? NSRange(location: text.utf16.count, length: 0)
                    : NSRange(location: editor.string.utf16.count, length: 0)
                editor.setSelectedRange(range)
            }
            keyboardFocus?.consume(request)
        }
    }

    private var textField: some View {
        let style = ComposerTextStyle(scale: interfaceScale, font: theme.font, codeFont: codeFont,
                                      text: theme[ThemeMode(colorScheme)].text, isBashMode: isBashMode)
        let baseline = style.firstBaseline
        return ComposerTextField(
            text: $draft.text, placeholder: suggestion ?? placeholder, accessibilityLabel: placeholder,
            accessibilityHint: accessibilityHint, style: style,
            lineLimit: metrics.lineLimit, minHeight: metrics.minTextHeight,
            actions: textActions)
            .alignmentGuide(.firstTextBaseline) { _ in baseline }
            .focused(isFocused)
    }

    private var textActions: ComposerTextActions {
        ComposerTextActions(
            key: { event, textView in handleKey(event, in: textView) },
            composingKey: { event in
                guard [36, 76].contains(event.keyCode), let chord = MacKeyChord(event: MacShortcutEvent(event)) else { return }
                fieldContext.composedReturn = ComposerReturnKey.resolve(chord, send: sendShortcut, draft: draft.text)
            },
            newline: {
                guard let composed = fieldContext.takeComposedReturn() else { return false }
                takeReturn(composed)
                return true
            },
            compositionEnded: { [draft] editor in
                let range = editor.selectedRange(), text = editor.string
                promptCaret = ComposerCaret(text: text, selection: range)
                draft.rememberSelection(range, in: text)
            })
    }

    private func handleKey(_ event: NSEvent, in textView: ComposerMarkdownTextView) -> Bool {
        fieldContext.composedReturn = nil
        let shortcut = MacShortcutEvent(event)
        if MacShortcut.composerEscape.matches(shortcut) {
            if event.isARepeat { return true }
            if typedCommandQuery != nil { dismissedCommandText = draft.text }
            else if typedMention != nil { dismissedMentionText = draft.text }
            else { onEscape() }
            return true
        }
        if let chord = MacKeyChord(event: shortcut),
           let key = ComposerReturnKey.resolve(chord, send: sendShortcut, draft: draft.text) {
            if key == .newline || !event.isARepeat { takeReturn(key) }
            return true
        }
        if MacShortcut.previousSuggestion.matches(shortcut) { return moveHighlight(by: -1) }
        if MacShortcut.nextSuggestion.matches(shortcut) { return moveHighlight(by: 1) }
        if MacShortcut.acceptSuggestion.matches(shortcut) {
            return suggestion != nil && draft.text.isEmpty && takeSuggestion?() == true
        }
        guard MacShortcut.complete.matches(shortcut) else { return false }
        if typedCommandQuery != nil {
            guard let command = highlightedCommand else { return false }
            commands?.choose(command)
            return true
        }
        if let mention = typedMention {
            if let party = mentionChoices.highlightedParty {
                insertParty(party, replacing: mention)
                return true
            }
            let text = draft.text
            return fileMentions.press(take: { match in
                if draft.text == text { insertMention(match, replacing: mention) }
            })
        }
        let modifiers = MacShortcutPreferences.shared.snapshot.overrides[MacShortcut.complete.id] == nil
            ? EventModifiers(shortcutFlags: event.modifierFlags) : []
        if ComposerTypedLists.takesSuggestion(modifiers: modifiers, isRepeat: event.isARepeat,
                                              hasMarkedText: false, take: takeSuggestion) { return true }
        if textView.indentMarkdown(outdent: false) { return true }
        return ComposerTypedLists.takesSuggestion(modifiers: modifiers, isRepeat: event.isARepeat,
                                                  hasMarkedText: false, take: onTab)
    }

    private var typedCommandQuery: String? {
        ComposerTypedLists.commandQuery(
            in: draft.text, offersCommands: commands != nil, isFocused: isFocused.wrappedValue,
            isCommandMenuOpen: isCommandMenuOpen, isBashMode: isBashMode, dismissedText: dismissedCommandText)
    }

    private var highlightedCommand: ProviderComposerCommand? {
        guard let query = typedCommandQuery, let commands else { return nil }
        let matches = ComposerCommands.matching(commands.commands, query: query)
        return matches.indices.contains(commandHighlight) ? matches[commandHighlight] : matches.first
    }

    private var typedMention: ComposerMentionToken? {
        ComposerTypedLists.mention(
            in: draft.text, caret: promptCaret,
            offersMentions: mentionSearch != nil || input?.showsMentionControl == true || mentionParties != nil,
            hasRoots: mentionSearch != nil || !mentionRoots.isEmpty || mentionParties != nil, isFocused: isFocused.wrappedValue, isMenuOpen: isMenuOpen,
            isBashMode: isBashMode, showsCommands: typedCommandQuery != nil, dismissedText: dismissedMentionText)
    }

    private func moveHighlight(by offset: Int) -> Bool {
        if let query = typedCommandQuery {
            let count = commands.map { ComposerCommands.matching($0.commands, query: query).count } ?? 0
            guard let highlight = ComposerTypedLists.movedCommandHighlight(
                commandHighlight, by: offset, count: count, hasMarkedText: ComposerFieldEditor.hasMarkedText)
            else { return false }
            commandHighlight = highlight
            return true
        }
        if typedMention != nil, mentionParties != nil, !ComposerFieldEditor.hasMarkedText {
            var choices = mentionChoices
            guard choices.count > 0 else { return false }
            choices.move(by: offset)
            partyHighlight = choices.highlight
            if let file = choices.fileHighlight { fileMentions.highlight(at: file) }
            return true
        }
        guard typedMention != nil, !fileMentions.matches.isEmpty, !ComposerFieldEditor.hasMarkedText else {
            return false
        }
        fileMentions.moveHighlight(by: offset)
        return true
    }

    private var mentionChoices: ComposerMentionChoices {
        guard let mentionParties, let mention = typedMention else {
            return ComposerMentionChoices(parties: [], fileCount: 0)
        }
        let all = mentionParties()
        let parties = ComposerMentionParties.matching(
            ComposerMentionParties.available(all, text: draft.text, typing: mention), query: mention.query)
        return ComposerMentionChoices(parties: parties, fileCount: fileMentions.matches.count,
                                      highlight: min(partyHighlight, max(0, parties.count + fileMentions.matches.count - 1)),
                                      isFull: ComposerMentionParties.isFull(all, text: draft.text, typing: mention))
    }

    private func insertParty(_ party: BotParty, replacing token: ComposerMentionToken) {
        guard let edit = ComposerMentionParties.replacing(token, with: party, in: draft.text) else { return }
        draft.text = edit.text
        dismissedMentionText = draft.text
        partyHighlight = 0
        fileMentions.reset()
        isFocused.wrappedValue = true
        ComposerFieldEditor.placeCaret(at: edit.caret, in: draft, isFocused: isFocused)
    }

    private var typedListTakesReturn: Bool {
        typedCommandQuery != nil
            || (typedMention != nil && (fileMentions.highlightedMatch != nil || mentionChoices.highlightedParty != nil))
    }

    private func takeReturn(_ key: ComposerReturnKey) {
        if let command = highlightedCommand {
            commands?.choose(command)
        } else if let query = typedCommandQuery, commands?.neverText.contains(query.lowercased()) == true {
            return
        } else {
            let text = draft.text
            if let mention = typedMention, let party = mentionChoices.highlightedParty {
                insertParty(party, replacing: mention)
                return
            }
            if let mention = typedMention, fileMentions.press(take: { match in
                if draft.text == text { insertMention(match, replacing: mention) }
            }, otherwise: {
                if draft.text == text { answerReturn(key) }
            }) { return }
            answerReturn(key)
        }
    }

    private func answerReturn(_ key: ComposerReturnKey) {
        switch key {
        case .send: onSubmit()
        case .alternate: (onAlternateSubmit ?? onSubmit)()
        case .newline: fieldContext.insertLine(into: draft)
        }
    }

    private func insertMention(_ match: WorkspaceFileMatch, replacing token: ComposerMentionToken) {
        let edit = onInsertMention.map { $0(match, token) } ?? draft.insertMention(match, replacing: token)
        guard let edit else { return }
        dismissedMentionText = draft.text
        fileMentions.reset()
        isFocused.wrappedValue = true
        guard let caret = edit.caret else { return }
        ComposerFieldEditor.placeCaret(at: caret, in: draft, isFocused: isFocused)
    }
}

extension ComposerEditor where Header == EmptyView, Chips == EmptyView {
    init(
        draft: Draft,
        placeholder: String,
        accessibilityHint: String? = nil,
        metrics: ComposerEditorMetrics,
        input: HarnessComposerInputPolicy?,
        mentionRoots: [URL],
        commands: ComposerEditorCommands?,
        isCommandMenuOpen: Bool,
        isMenuOpen: Bool,
        isFocused: FocusState<Bool>.Binding,
        onSubmit: @escaping () -> Void,
        onEscape: @escaping () -> Void = {},
        onTab: (() -> Bool)? = nil,
        onCommandQueryChange: @escaping (_ old: String?, _ new: String?) -> Void = { _, _ in },
        @ViewBuilder footer: () -> Footer
    ) {
        self.init(draft: draft, placeholder: placeholder, accessibilityHint: accessibilityHint, metrics: metrics,
                  input: input, mentionRoots: mentionRoots, commands: commands, isCommandMenuOpen: isCommandMenuOpen,
                  isMenuOpen: isMenuOpen, isFocused: isFocused, onSubmit: onSubmit, onEscape: onEscape, onTab: onTab,
                  onCommandQueryChange: onCommandQueryChange,
                  header: { EmptyView() }, chips: { EmptyView() }, footer: footer)
    }
}

extension ComposerTypedLists {
    static func takesSuggestion(modifiers: EventModifiers, isRepeat: Bool, hasMarkedText: Bool,
                                take: (() -> Bool)?) -> Bool {
        guard let take, !isRepeat, !hasMarkedText,
              modifiers.intersection([.shift, .option, .control, .command]).isEmpty else { return false }
        return take()
    }
}

enum ComposerReturnKey: Equatable {
    case send
    case alternate
    case newline

    var command: MacShortcut {
        switch self {
        case .send: .composerSend
        case .alternate: .composerAlternate
        case .newline: .composerNewline
        }
    }

    static func keys(send: SendShortcut) -> Set<KeyEquivalent> {
        let prefs = MacShortcutPreferences.shared
        return Set([KeyEquivalent.return] + [Self.send, .alternate, .newline].compactMap {
            prefs.binding(for: $0.command, send: send)?.key
        })
    }

    static func resolve(_ chord: MacKeyChord, send: SendShortcut, draft: String,
                        preferences: MacShortcutPreferences = .shared) -> Self? {
        let overrides = preferences.snapshot.overrides
        if !overrides.isEmpty {
            for action in [Self.send, .alternate, .newline] {
                if let value = overrides[action.command.id], MacKeyChord(notation: value) == chord { return action }
            }
        }
        guard chord.key == "\r", let action = Self(chord.modifiers, sendShortcut: send, draft: draft),
              overrides.isEmpty || overrides[action.command.id] == nil else { return nil }
        return action
    }

    init?(_ modifiers: EventModifiers, sendShortcut: SendShortcut, draft: String) {
        let flags = modifiers.intersection([.shift, .option, .control, .command])
        if flags.isEmpty { self = sendShortcut.returnSends(draft) ? .send : .newline }
        else if flags == MacShortcut.composerAlternate.defaultBinding(send: sendShortcut).modifiers { self = .alternate }
        else if flags == MacShortcut.composerSend.defaultBinding(send: sendShortcut).modifiers { self = .send }
        else if flags == MacShortcut.composerNewline.defaultBinding().modifiers { self = .newline }
        else { return nil }
    }

    init?(_ flags: NSEvent.ModifierFlags, sendShortcut: SendShortcut, draft: String) {
        self.init(EventModifiers(shortcutFlags: flags), sendShortcut: sendShortcut, draft: draft)
    }

    init?(event: NSEvent?, sendShortcut: SendShortcut, draft: String) {
        guard let event, event.type == .keyDown, [36, 76].contains(event.keyCode) else { return nil }
        self.init(event.modifierFlags, sendShortcut: sendShortcut, draft: draft)
    }
}

enum ComposerShortcut {
    static func send(_ sendShortcut: SendShortcut) -> KeyboardShortcut? {
        MacShortcutPreferences.shared.binding(for: .composerSend, send: sendShortcut)
    }
    static var stop: KeyboardShortcut? { MacShortcut.composerEscape.binding }
    static var start: KeyboardShortcut? { MacShortcut.start.binding }
}

enum ComposerApprovalKey {
    static func allow(_ sendShortcut: SendShortcut) -> [KeyboardShortcut] {
        let prefs = MacShortcutPreferences.shared
        var bindings = [KeyboardShortcut]()
        if sendShortcut == .commandReturnForMultiline, prefs.snapshot.overrides[MacShortcut.composerSend.id] == nil {
            bindings.append(MacShortcut.composerSend.defaultBinding())
        }
        if let send = ComposerShortcut.send(sendShortcut) { bindings.append(send) }
        if sendShortcut == .return, let alternate = prefs.binding(for: .composerAlternate, send: sendShortcut) {
            bindings.append(alternate)
        }
        return bindings
    }

    static var deny: [KeyboardShortcut] { [ComposerShortcut.stop].compactMap { $0 } }
}

@MainActor
final class ComposerFieldContext {
    weak var window: NSWindow?
    var composedReturn: ComposerReturnKey?

    var editor: NSTextView? {
        if let editor = window?.firstResponder as? NSTextView, editor.isEditable { return editor }
        return ComposerFieldEditor.focused
    }

    var hasMarkedText: Bool {
        editor?.hasMarkedText() == true || ComposerFieldEditor.hasMarkedText
    }

    func takeComposedReturn() -> ComposerReturnKey? {
        defer { composedReturn = nil }
        return composedReturn
    }

    func insertLine(into draft: some ComposerDraftEditing) {
        if let editor, editor.string.utf16.elementsEqual(draft.text.utf16) {
            editor.insertNewlineIgnoringFieldEditor(nil)
        } else {
            draft.text += "\n"
        }
    }
}

private struct ComposerWindowProbe: NSViewRepresentable {
    let context: ComposerFieldContext

    func makeNSView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.fieldContext = self.context
        return view
    }

    func updateNSView(_ view: ProbeView, context: Context) {
        view.fieldContext = self.context
        self.context.window = view.window
    }

    final class ProbeView: NSView {
        weak var fieldContext: ComposerFieldContext?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            fieldContext?.window = window
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

@MainActor
enum ComposerFieldEditor {
    static var focused: NSTextView? {
        guard let editor = NSApplication.shared.keyWindow?.firstResponder as? NSTextView, editor.isEditable else { return nil }
        return editor
    }

    static var hasMarkedText: Bool { MacShortcut.isComposingText }

    static func placeCaret(at location: Int?, in draft: some ComposerDraftEditing, isFocused: FocusState<Bool>.Binding) {
        Task { @MainActor in
            await Task.yield()
            guard isFocused.wrappedValue, let editor = focused,
                  editor.string.utf16.elementsEqual(draft.text.utf16) else { return }
            editor.setSelectedRange(NSRange(location: location ?? editor.string.utf16.count, length: 0))
        }
    }

    static func insert(_ command: ProviderComposerCommand, into draft: some ComposerDraftEditing,
                       isFocused: FocusState<Bool>.Binding) {
        draft.insertCommand(command)
        isFocused.wrappedValue = true
        placeCaret(at: nil, in: draft, isFocused: isFocused)
    }
}

extension ComposerDraftEditing {
    func receive(_ input: ComposerExternalInput, policy: HarnessComposerInputPolicy) {
        switch input {
        case let .files(urls):
            attachFiles(urls, policy: policy)
        case let .image(data, type):
            attachPastedImage(policy: policy) { ComposerExternalInput.pngData(data, type: type) }
        }
    }

    func attachPastedImage(_ data: Data, type: NSPasteboard.PasteboardType) async {
        await attachPastedImage { ComposerExternalInput.pngData(data, type: type) }
    }
}

enum ComposerChipContent: Equatable {
    case thumbnail(URL, name: String)
    case label(symbol: String, text: String)

    init(_ input: CodexUserInput) {
        switch input {
        case let .image(url, _) where TranscriptImageThumbnails.canPreview(url),
             let .localImage(url, _) where TranscriptImageThumbnails.canPreview(url):
            self = .thumbnail(url, name: input.chipLabel)
        default:
            self = .label(symbol: Self.symbol(for: input), text: input.chipLabel)
        }
    }

    static func symbol(for input: CodexUserInput) -> String {
        switch input {
        case .text: "text.alignleft"
        case .image, .localImage: "photo"
        case .audio, .localAudio: "waveform"
        case .skill: "wand.and.stars"
        case .mention: "at"
        case .unknown: "questionmark"
        }
    }
}

struct ComposerInputChip: View {
    let input: CodexUserInput
    var window: NSWindow?
    var onMarkedUp: ((URL) -> Void)?
    let onRemove: () -> Void

    var body: some View {
        switch ComposerChipContent(input) {
        case let .thumbnail(url, name):
            ComposerImageChip(url: url, name: name, onMarkup: markup(url), onRemove: onRemove)
        case let .label(symbol, text):
            ComposerLabelChip(symbol: symbol, label: text,
                              note: NewDesign.isOn && Self.goesAsPath(input) ? L10n.string("Sent as a path") : nil,
                              onRemove: onRemove)
        }
    }

    static func goesAsPath(_ input: CodexUserInput) -> Bool {
        guard case let .mention(_, url) = input else { return false }
        return url.pathExtension.lowercased() == "pdf" || CodexUserInput.localAttachmentKind(for: url) != .unsupported
    }

    private func markup(_ url: URL) -> (() -> Void)? {
        guard case .localImage = input, url.isFileURL, let onMarkedUp else { return nil }
        return { [window] in ImageMarkupPresenter.open(url, window, onMarkedUp) }
    }
}

struct ComposerLabelChip: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let symbol: String
    let label: String
    var note: String?
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
            Text(label)
                .lineLimit(1)
            if let note {
                Text(verbatim: "· " + note)
                    .foregroundStyle(ParityTheme.text2)
                    .lineLimit(1)
                    .help(L10n.string("The harness gets this file's path and reads the file itself."))
            }
            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 8 * interfaceScale, weight: .bold))
            }
            .buttonStyle(.plain)
            .parityPointer()
            .accessibilityLabel(L10n.string("Remove attachment"))
            .help(L10n.string("Remove attachment"))
        }
        .font(.yardlet(.caption2, scale: interfaceScale))
        .foregroundStyle(.secondaryText)
        .padding(.horizontal, 7)
        .frame(height: 24 * interfaceScale)
        .background(ParityTheme.subtleFill, in: Capsule())
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.string("Attached input"))
        .accessibilityValue(label)
    }
}

struct ComposerImageChip: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let url: URL
    let name: String
    var onMarkup: (() -> Void)?
    let onRemove: () -> Void

    static let side: CGFloat = 48

    @State private var loaded: (url: URL, preview: TranscriptImageThumbnails.Preview)?
    @Environment(\.openImageViewer) private var openImageViewer

    var body: some View {
        content
            .task(id: url) {
                let preview = await TranscriptImageThumbnails.shared.preview(for: url)
                guard !Task.isCancelled else { return }
                loaded = (url, preview)
            }
    }

    @ViewBuilder
    private var content: some View {
        if case .unavailable? = preview {
            ComposerLabelChip(symbol: "photo", label: name, onRemove: onRemove)
        } else {
            tile
        }
    }

    private var tile: some View {
        let shape = RoundedRectangle(cornerRadius: 8)
        return ZStack {
            shape.fill(ParityTheme.subtleFill)
            if case let .image(image)? = preview {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
                    .frame(width: Self.side, height: Self.side)
            }
        }
        .frame(width: Self.side, height: Self.side)
        .clipShape(shape)
        .overlay { shape.stroke(ParityTheme.separator) }
        .contentShape(shape)
        .onTapGesture(perform: open)
        .parityPointer()
        .accessibilityElement()
        .accessibilityLabel(name)
        .accessibilityAddTraits(.isImage)
        .accessibilityAction { open() }
        .accessibilityAction(named: L10n.string("Mark Up")) { onMarkup?() }
        .overlay(alignment: .topTrailing) {
            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 7 * interfaceScale, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 16, height: 16)
                    .background(.black.opacity(0.6), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .parityPointer()
            .padding(3)
            .accessibilityLabel(L10n.string("Remove attachment"))
            .help(L10n.string("Remove attachment"))
        }
        .help(L10n.format("%@ · Click to view", name))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.string("Attached input"))
        .accessibilityValue(name)
    }

    private func open() {
        openImageViewer(ImageViewerRequest(items: [ImageViewerItem(name: name, source: .url(url))], index: 0,
                                           markUp: onMarkup))
    }

    private var preview: TranscriptImageThumbnails.Preview? {
        if let loaded, loaded.url == url { return loaded.preview }
        return TranscriptImageThumbnails.shared.cachedPreview(for: url)
    }
}

private struct ComposerEditorSurface: ViewModifier {
    let isFocused: Bool
    let isBashMode: Bool
    let emphasis: SplitPaneEmphasis

    @ViewBuilder
    func body(content: Content) -> some View {
        if NewDesign.isOn {
            content.modifier(DesignComposerSurface(isFocused: isFocused, accentBorder: isBashMode))
        } else {
            content
                .background {
                    let shape = RoundedRectangle(cornerRadius: ParityTheme.composerCornerRadius, style: .continuous)
                    if emphasis == .unfocused {
                        shape.fill(ParityTheme.canvas).overlay(shape.fill(ParityTheme.subtleFill))
                    } else {
                        shape.fill(ParityTheme.input)
                    }
                }
                .parityElevatedSurface(
                    cornerRadius: ParityTheme.composerCornerRadius,
                    isFocused: isFocused,
                    accentBorder: isBashMode,
                    showsFocusRing: true,
                    emphasis: emphasis.composer
                )
        }
    }
}
