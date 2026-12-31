import AppKit
import SwiftUI

struct NotesSidebarList: View {
    let book: NoteBook
    let onOpen: (String) -> Void
    let onCreate: () -> Void
    @Environment(\.yardletInterfaceScale) private var scale
    @Environment(\.openWindowItemInNewTab) private var openInNewTab

    var body: some View {
        let ordered = book.ordered
        ScrollView {
            LazyVStack(alignment: .leading, spacing: SidebarMetrics.rowSpacing) {
                if !ordered.pinned.isEmpty {
                    heading(L10n.string("Pinned"), showsAdd: true)
                    ForEach(ordered.pinned) { row($0, isPinned: true) }
                }
                heading(L10n.string("Recent"), showsAdd: ordered.pinned.isEmpty)
                    .padding(.top, ordered.pinned.isEmpty ? 0 : ParitySpace.s8)
                if book.notes.isEmpty {
                    Text(L10n.string("No notes yet"))
                        .font(.parity(.caption, scale: scale))
                        .foregroundStyle(ParityTheme.text2)
                        .padding(.horizontal, 11)
                        .padding(.top, ParitySpace.s4)
                }
                ForEach(ordered.recent) { row($0, isPinned: false) }
            }
            .padding(.horizontal, SidebarMetrics.rowInset + 6)
            .padding(.top, ParitySpace.s8)
            .padding(.bottom, ParitySpace.s12)
        }
        .scrollIndicators(.never)
    }

    private func heading(_ title: String, showsAdd: Bool) -> some View {
        HStack(spacing: 0) {
            Text(title)
                .font(.parity(.caption, weight: .medium, scale: scale))
                .foregroundStyle(ParityTheme.text2)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            if showsAdd {
                DesignIconButton(systemName: "plus", help: L10n.string("New note"), size: 24,
                                 shortcut: NoteShortcut.newNote, action: onCreate)
            }
        }
        .padding(.leading, 11)
        .padding(.trailing, 2)
        .frame(height: 28 * scale)
    }

    private func row(_ note: NoteSummary, isPinned: Bool) -> some View {
        NoteSidebarRow(note: note, isSelected: book.selection == note.name) { onOpen(note.name) }
            .contextMenu {
                if let openInNewTab {
                    Button(L10n.string("Open in New Tab")) { openInNewTab.open(.notes(note.name)) }
                    Divider()
                }
                Button(L10n.string(isPinned ? "Unpin" : "Pin")) { book.togglePin(note.name) }
                Button(L10n.string("Show in Finder")) {
                    if let url = book.url(of: note.name) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                }
                Divider()
                Button(L10n.string("Move to Trash"), role: .destructive) { book.moveToTrash(note.name) }
            }
    }
}

enum NoteShortcut {
    static let newNote = KeyboardShortcut("n", modifiers: [.command, .shift])
}

private struct NoteSidebarRow: View {
    let note: NoteSummary
    let isSelected: Bool
    let action: () -> Void
    @State private var isHovering = false
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                Text(note.title)
                    .font(.parity(.control, weight: isSelected ? .medium : .regular, scale: scale))
                    .foregroundStyle(ParityTheme.text)
                HStack(spacing: 6) {
                    Text(MailText.listTime(note.modified)).monospacedDigit()
                    if !note.excerpt.isEmpty { Text(note.excerpt) }
                }
                .font(.parity(.caption, scale: scale))
                .foregroundStyle(ParityTheme.text2)
            }
            .lineLimit(1)
            .padding(.horizontal, 11)
            .frame(maxWidth: .infinity, minHeight: 50 * scale, alignment: .leading)
            .modifier(SidebarRowSurface(isSelected: isSelected, fill: isHovering ? ParityTheme.hoverFill : .clear))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .accessibilityLabel(note.title)
        .accessibilityValue(note.excerpt)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
