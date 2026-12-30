import SwiftUI

extension CommandPaletteItem {
    init(id: String, title: String, subtitle: String, systemName: String, shortcut: KeyboardShortcut?,
         action: @escaping () -> Void) {
        self.init(id: id, title: title, subtitle: subtitle, systemName: systemName, keys: shortcut?.displayText,
                  action: action)
    }
}

struct CommandPaletteView: View {
    @Environment(\.dismiss) private var dismiss
    let items: [CommandPaletteItem]
    var tasks: [CommandPaletteItem] = []
    var notes: [CommandPaletteItem] = []
    var settings: (String) -> [CommandPaletteItem] = { _ in [] }
    let onSelect: (CommandPaletteItem) -> Void
    @State private var query = ""
    @State private var selectedIndex: Int?
    @FocusState private var isSearchFocused: Bool

    private var filteredItems: [CommandPaletteItem] {
        CommandPaletteSelection.shown(commands: items, tasks: tasks, notes: notes, settings: settings, query: query)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "command")
                    .foregroundStyle(.secondaryText)
                TextField(designPrompt: L10n.string("Search tasks and commands"), text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15))
                    .focused($isSearchFocused)
                    .accessibilityLabel(L10n.string("Search tasks and commands"))
                Button(L10n.string("Cancel")) { dismiss() }
                    .controlSize(.small)
            }
            .padding(14)

            Rectangle().fill(ParityTheme.separator).frame(height: 1)

            if filteredItems.isEmpty {
                ContentUnavailableView(
                    L10n.string("No matching tasks or commands"),
                    systemImage: "command"
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(filteredItems.enumerated()), id: \.element.id) { index, item in
                                if let heading = item.heading(after: index == 0 ? nil : filteredItems[index - 1]) {
                                    Text(heading)
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(.secondaryText)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.horizontal, 12)
                                        .padding(.top, index == 0 ? 2 : 10)
                                        .padding(.bottom, 2)
                                        .accessibilityAddTraits(.isHeader)
                                }
                                Button {
                                    selectedIndex = index
                                    onSelect(item)
                                    dismiss()
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: item.systemName)
                                            .frame(width: 22)
                                            .foregroundStyle(.secondaryText)
                                        Text(item.title)
                                            .font(.callout.weight(.medium))
                                            .lineLimit(1)
                                            .help(item.title)
                                        Spacer(minLength: 0)
                                        if item.isTask || item.isSetting || item.isNote {
                                            Text(item.subtitle)
                                                .font(.callout)
                                                .foregroundStyle(.secondaryText)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                        } else if let keys = item.keys {
                                            Text(keys)
                                                .font(.callout)
                                                .foregroundStyle(.secondaryText)
                                                .fixedSize()
                                                .accessibilityHidden(true)
                                        }
                                    }
                                    .padding(.horizontal, 12)
                                    .frame(height: 36)
                                    .contentShape(Rectangle())
                                }
                                .id(item.id)
                                .buttonStyle(.borderless)
                                .parityPointer()
                                .background(
                                    index == selectedIndex
                                        ? ParityTheme.selectedFill
                                        : .clear,
                                    in: RoundedRectangle(cornerRadius: 7)
                                )
                                .accessibilityElement(children: .combine)
                                .accessibilityLabel(item.spokenName)
                                .accessibilityAddTraits(index == selectedIndex ? .isSelected : [])
                            }
                        }
                        .padding(8)
                    }
                    .onChange(of: selectedIndex) { _, index in
                        guard let index, filteredItems.indices.contains(index) else { return }
                        proxy.scrollTo(filteredItems[index].id)
                    }
                    .onChange(of: query) { _, _ in
                        if let first = filteredItems.first { proxy.scrollTo(first.id, anchor: .top) }
                    }
                }
            }
        }
        .frame(width: 520, height: 420)
        .background(ParityTheme.canvas)
        .onMacKeyPress(.paletteNext) {
            moveSelection(by: 1)
            return .handled
        }
        .onMacKeyPress(.palettePrevious) {
            moveSelection(by: -1)
            return .handled
        }
        .onMacKeyPress(.paletteChoose) {
            guard !filteredItems.isEmpty else { return .ignored }
            runSelected()
            return .handled
        }
        .modalInitialFocus($isSearchFocused)
        .modalKeyboardScope(.paletteClose) { dismiss() }
        .onAppear { selectedIndex = filteredItems.isEmpty ? nil : 0 }
        .onChange(of: query) { _, _ in
            selectedIndex = filteredItems.isEmpty ? nil : 0
        }
    }

    private func moveSelection(by offset: Int) {
        selectedIndex = CommandPaletteSelection.movedIndex(
            currentIndex: selectedIndex,
            count: filteredItems.count,
            offset: offset
        )
    }

    private func runSelected() {
        guard !filteredItems.isEmpty else { return }
        let index = min(max(selectedIndex ?? 0, 0), filteredItems.count - 1)
        let item = filteredItems[index]
        onSelect(item)
        dismiss()
    }
}
