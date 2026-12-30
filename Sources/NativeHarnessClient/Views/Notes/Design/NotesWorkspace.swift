import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct NotesWorkspace: View {
    let book: NoteBook
    let titleBar: (AnyView) -> AnyView
    let harness: HarnessDescriptor?
    let modelTitle: String?
    let reviser: NoteBook.Reviser
    let onHandoff: (String) -> Void
    @State private var focus = NoteEditorFocus()
    @State private var request = ""
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        VStack(spacing: 0) {
            titleBar(AnyView(NoteTitleRow(book: book, focus: focus)))
            if let conflict = book.conflict { NoteConflictBanner(book: book, conflict: conflict) }
            if book.selection != nil {
                editor
            } else {
                NotesEmptyState(hasNotes: !book.notes.isEmpty, onCreate: book.create)
            }
        }
        .background(ParityTheme.canvas)
        .onAppear(perform: book.start)
        .onDisappear(perform: book.stop)
        .onChange(of: book.selection) { _, _ in request = "" }
        .alert(L10n.string("Notes"), isPresented: Binding(get: { book.failure != nil }, set: { if !$0 { book.failure = nil } })) {
            Button(L10n.string("OK")) { book.failure = nil }
        } message: {
            Text(book.failure ?? "")
        }
    }

    private var editor: some View {
        GeometryReader { proxy in
            ScrollView {
                NoteEditor(book: book, focus: focus, text: book.text, loadID: book.loadID, edit: book.pendingEdit,
                           revision: book.revision, cardHeight: focus.cardHeight, minHeight: max(120, proxy.size.height - 130),
                           focusesOnLoad: true, onRevise: { revise(instruction: "") })
                    .overlay(alignment: .topLeading) { revisionCard }
                    .frame(maxWidth: 620)
                    .padding(.horizontal, 34)
                    .padding(.top, 34)
                    .padding(.bottom, 30)
                    .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.automatic)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                NoteAskBar(request: $request, hasSelection: focus.selection.length > 0, asking: book.asking, harness: harness,
                           modelTitle: modelTitle, onSend: send, onDismissFailure: book.clearRevision)
                    .frame(maxWidth: .infinity)
                    .background { DesignBarFade() }
            }
        }
    }

    @ViewBuilder private var revisionCard: some View {
        if let revision = book.revision, let frame = focus.revisionFrame {
            NoteRevisionCard(revision: revision, onKeep: book.clearRevision, onReplace: book.acceptRevision)
                .padding(.horizontal, -16)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { focus.cardHeight = $0 }
                .offset(y: frame.minY - NoteTextView.cardOffset)
                .transition(.opacity)
        }
    }

    private func send() {
        book.commitTyping()
        if focus.selection.length > 0 {
            revise(instruction: request)
        } else if request.hasWords {
            onHandoff(book.handoff(request))
            request = ""
        }
    }

    private func revise(instruction: String) {
        book.commitTyping()
        guard focus.selection.length > 0 else { return }
        book.revise(focus.selection, instruction: instruction, using: reviser)
        request = ""
    }
}

private struct NoteTitleRow: View {
    let book: NoteBook
    let focus: NoteEditorFocus
    @Environment(\.yardletInterfaceScale) private var scale

    private var status: String? {
        switch book.status {
        case .idle, .saved: book.selection == nil ? nil : L10n.string("Saved")
        case .edited: L10n.string("Edited")
        case .saving: L10n.string("Saving…")
        case let .failed(message): message
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            if let status {
                Text(status)
                    .font(.parity(.caption, scale: scale))
                    .foregroundStyle(book.status.isFailure ? ParityTheme.statusBad : ParityTheme.text2)
                    .lineLimit(1)
                    .help(book.selection.map { book.url(of: $0)?.path(percentEncoded: false) ?? $0 } ?? "")
            }
            WindowDragRegion().frame(minWidth: 8, maxWidth: .infinity)
            if book.selection != nil {
                DesignGlassBar {
                    Menu {
                        ForEach(NoteFormat.allCases) { format in
                            Button(format.title) { apply(format) }
                        }
                    } label: {
                        Image(systemName: "textformat")
                    }
                    .menuStyle(.button)
                    .menuIndicator(.hidden)
                    .buttonStyle(DesignGlassToolStyle())
                    .fixedSize()
                    .help(L10n.string("Format"))
                    .accessibilityLabel(L10n.string("Format"))
                    DesignGlassTool(systemName: "photo", help: L10n.string("Insert image…"), action: chooseImage)
                    if let name = book.selection, let url = book.url(of: name) {
                        ShareLink(item: url) { Image(systemName: "square.and.arrow.up") }
                            .buttonStyle(DesignGlassToolStyle())
                            .help(L10n.string("Share"))
                            .accessibilityLabel(L10n.string("Share"))
                    }
                }
                .fixedSize()
            }
        }
    }

    private func apply(_ format: NoteFormat) {
        book.commitTyping()
        guard let change = NoteMarkdown.applying(format, to: book.text, selection: focus.selection) else { return }
        book.apply(change.range, replacement: change.replacement, selecting: change.selection)
        focus.focus()
    }

    private func chooseImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        book.commitTyping()
        let range = focus.selection
        guard panel.runModal() == .OK, let url = panel.url else { return }
        book.insertImage(from: url, at: range)
        focus.focus()
    }
}

private extension NoteBook.Status {
    var isFailure: Bool { if case .failed = self { true } else { false } }
}

private struct NoteConflictBanner: View {
    let book: NoteBook
    let conflict: NoteBook.Conflict
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(ParityTheme.statusWarning)
                .accessibilityHidden(true)
            Text(conflict == .changed ? L10n.string("This note changed in another app. Your edits are kept here.")
                                      : L10n.string("This note was moved or deleted in another app. Your edits are kept here."))
                .font(.parity(.control, scale: scale))
                .foregroundStyle(ParityTheme.text)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if conflict == .changed {
                Button(L10n.string("Use Other Version"), action: book.reloadFromDisk)
                    .designButton(.secondary, height: DesignMetrics.small)
            } else {
                Button(L10n.string("Close Note"), action: book.close)
                    .designButton(.secondary, height: DesignMetrics.small)
            }
            Button(L10n.string("Keep Mine"), action: book.keepMine)
                .designButton(.primary, height: DesignMetrics.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(ParityTheme.card, in: RoundedRectangle(cornerRadius: ParityRadius.surface, style: .continuous))
        .padding(.horizontal, 14)
        .padding(.bottom, 6)
        .accessibilityElement(children: .contain)
    }
}

private struct NotesEmptyState: View {
    let hasNotes: Bool
    let onCreate: () -> Void
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        VStack(spacing: ParitySpace.s12) {
            Text(L10n.string(hasNotes ? "No note open" : "No notes yet"))
                .font(.parity(.section, scale: scale))
                .foregroundStyle(ParityTheme.text)
            Text(L10n.string("Notes are saved as Markdown files. The first line is the title."))
                .font(.parity(.body, scale: scale))
                .foregroundStyle(ParityTheme.text2)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button(L10n.string("New note"), action: onCreate)
                .designButton(.primary)
                .help(ShortcutHelp.text(L10n.string("New note"), NoteShortcut.newNote))
                .padding(.top, ParitySpace.s4)
        }
        .frame(maxWidth: 420)
        .padding(.horizontal, 24)
        .padding(.bottom, 60)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
