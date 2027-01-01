import SwiftUI

struct MailMoveList: View {
    let keys: [MailThreadKey]
    let center: MailboxCenter
    let window: MailWindowState
    var offersSpam = false
    let onDone: () -> Void
    @State private var query = ""
    @State private var current: String?
    @FocusState private var isSearching: Bool
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        let places = MailThreadMenu.destinations(of: window.origins(of: keys, in: center), matching: query, in: center)
        VStack(alignment: .leading, spacing: 4) {
            DesignField(label: L10n.string("Find a mailbox"), text: $query, prompt: L10n.string("Find a mailbox"), kind: .search,
                        focus: $isSearching)
                .onSubmit { if let first = places.first { move(to: first) } }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(places) { place in
                        row(place.folder.role == .label ? "folder" : MailFolderIcon.name(place.folder.role, all: false),
                            place.folder.name, detail: place.parents.joined(separator: " › "), id: place.id) { move(to: place) }
                    }
                    if places.isEmpty {
                        Text(L10n.string("No mailboxes found"))
                            .font(.parity(.caption, scale: scale)).foregroundStyle(ParityTheme.text2).padding(10)
                    }
                }
            }
            .frame(height: min(300, CGFloat(max(1, places.count)) * 33) * scale)
            if offersSpam {
                DesignRule().padding(.horizontal, 10)
                row("exclamationmark.octagon", L10n.string("Report as spam"), detail: "", id: "//spam") {
                    window.apply(.spam, to: keys, in: center)
                    onDone()
                }
            }
        }
        .padding(DesignMenuPanelMetrics.padding)
        .frame(width: DesignMailMetrics.moveWidth * scale)
        .onAppear { isSearching = true }
    }

    private func move(to place: MailThreadMenu.Destination) {
        window.move(keys, to: place.place, in: center)
        onDone()
    }

    private func row(_ systemName: String, _ title: String, detail: String, id: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            HStack(spacing: 9) {
                Image(systemName: systemName).fontWeight(.medium).foregroundStyle(ParityTheme.text2).frame(width: 18 * scale)
                Text(title).foregroundStyle(ParityTheme.text).layoutPriority(1)
                Text(detail).font(.parity(.caption, scale: scale)).foregroundStyle(ParityTheme.text2)
                Spacer(minLength: 0)
            }
            .font(.parity(.control, scale: scale))
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(height: 32 * scale)
            .background(current == id ? ParityTheme.selectedFill : .clear, in: .rect(cornerRadius: 10, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .parityPointer()
        .onHover { current = $0 ? id : nil }
        .accessibilityLabel(title)
        .accessibilityValue(detail)
    }
}
