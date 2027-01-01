import SwiftUI

struct DesignCommandPaletteLayer: View {
    let palette: DesignCommandPalette
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(colorScheme == .dark ? 0.28 : 0.1)
                .contentShape(Rectangle())
                .onTapGesture(perform: palette.close)
                .accessibilityHidden(true)
            palette
                .frame(maxWidth: DesignCommandPalette.width)
                .padding(.horizontal, ParitySpace.s16)
                .padding(.top, DesignCommandPaletteMetrics.above)
        }
        .ignoresSafeArea()
    }
}

struct DesignCommandPalette: View {
    static let width: CGFloat = DesignCommandPaletteMetrics.width
    private static let listHeight: CGFloat = DesignCommandPaletteMetrics.listMaximumHeight

    let items: [CommandPaletteItem]
    var tasks: [CommandPaletteItem] = []
    var notes: [CommandPaletteItem] = []
    var settings: (String) -> [CommandPaletteItem] = { _ in [] }
    var taskSearch: ((String) -> [CommandPaletteItem])?
    let onSelect: (CommandPaletteItem) -> Void
    let close: () -> Void

    @State private var query = ""
    @State private var selectedIndex: Int?
    @FocusState private var isSearchFocused: Bool
    @Environment(\.yardletInterfaceScale) private var scale

    private var shown: [CommandPaletteItem] {
        CommandPaletteSelection.shown(commands: items, tasks: tasks, notes: notes, settings: settings,
                                      taskSearch: taskSearch, query: query)
    }

    var body: some View {
        let shown = shown
        VStack(alignment: .leading, spacing: 0) {
            header
            DesignRule()
            if shown.isEmpty {
                Text(L10n.string("No matching tasks or commands"))
                    .font(.parity(.control, scale: scale))
                    .foregroundStyle(ParityTheme.text2)
                    .frame(maxWidth: .infinity, minHeight: 72)
            } else {
                list(shown)
            }
        }
        .designFloating(DesignCommandPaletteMetrics.radius)
        .onMacKeyPress(.paletteNext) { move(by: 1, in: shown.count); return .handled }
        .onMacKeyPress(.palettePrevious) { move(by: -1, in: shown.count); return .handled }
        .onMacKeyPress(.paletteChoose) {
            guard !shown.isEmpty else { return .ignored }
            choose(shown[min(max(selectedIndex ?? 0, 0), shown.count - 1)])
            return .handled
        }
        .modalInitialFocus($isSearchFocused)
        .modalKeyboardScope(.paletteClose, dismiss: close)
        .onAppear { selectedIndex = shown.isEmpty ? nil : 0 }
        .onChange(of: query) { _, _ in selectedIndex = self.shown.isEmpty ? nil : 0 }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 15 * scale, weight: .medium))
                .foregroundStyle(ParityTheme.text2)
                .accessibilityHidden(true)
            TextField(L10n.string("Search tasks and commands"), text: $query,
                      prompt: Text(L10n.string("Search tasks and commands")).foregroundStyle(ParityTheme.text2))
                .textFieldStyle(.plain)
                .font(.system(size: DesignCommandPaletteMetrics.searchText * scale))
                .foregroundStyle(ParityTheme.text)
                .focused($isSearchFocused)
                .accessibilityLabel(L10n.string("Search tasks and commands"))
            Text(verbatim: "esc")
                .font(.parity(.caption, scale: scale))
                .foregroundStyle(ParityTheme.text2)
                .fixedSize()
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 18)
        .frame(height: DesignCommandPaletteMetrics.search * scale)
    }

    private func list(_ shown: [CommandPaletteItem]) -> some View {
        let headings = shown.indices.map { CommandPaletteSelection.heading(of: shown[$0], after: $0 == 0 ? nil : shown[$0 - 1]) }
        let height = CGFloat(shown.count) * 37 * scale + CGFloat(headings.compactMap(\.self).count) * 30 * scale + 16
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(shown.enumerated()), id: \.element.id) { index, item in
                        if let heading = headings[index] {
                            Text(heading)
                                .font(.parity(.caption, weight: .medium, scale: scale))
                                .foregroundStyle(ParityTheme.text2)
                                .padding(.leading, 11)
                                .padding(.top, 9)
                                .padding(.bottom, 4)
                                .accessibilityAddTraits(.isHeader)
                        }
                        DesignCommandPaletteRow(item: item, isSelected: index == selectedIndex) { choose(item) }
                            .id(item.id)
                    }
                }
                .padding(8)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(height, Self.listHeight))
            .onChange(of: selectedIndex) { _, index in
                guard let index, shown.indices.contains(index) else { return }
                proxy.scrollTo(shown[index].id)
            }
        }
    }

    private func move(by offset: Int, in count: Int) {
        selectedIndex = CommandPaletteSelection.movedIndex(currentIndex: selectedIndex, count: count, offset: offset)
    }

    private func choose(_ item: CommandPaletteItem) {
        onSelect(item)
        close()
    }
}

private struct DesignCommandPaletteRow: View {
    let item: CommandPaletteItem
    let isSelected: Bool
    let action: () -> Void
    @State private var isHovering = false
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                icon.frame(width: 18 * scale)
                Text(item.title)
                    .font(.parity(.control, weight: isSelected ? .medium : .regular, scale: scale))
                    .foregroundStyle(ParityTheme.text)
                    .lineLimit(1)
                Spacer(minLength: ParitySpace.s12)
                if let detail {
                    Text(detail)
                        .font(.parity(.caption, scale: scale))
                        .foregroundStyle(isSelected ? ParityTheme.text : ParityTheme.text2)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .padding(.horizontal, 11)
            .frame(height: DesignCommandPaletteMetrics.row * scale)
            .contentShape(Rectangle())
            .background(isSelected ? ParityTheme.selectedFill : isHovering ? ParityTheme.hoverFill : .clear,
                        in: RoundedRectangle(cornerRadius: DesignCommandPaletteMetrics.rowRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .parityPointer()
        .onHover { isHovering = $0 }
        .help(item.title)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(item.spokenName)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder private var icon: some View {
        if !item.isMessage, let descriptor = item.harness.flatMap(HarnessCatalog.descriptor(for:)) {
            HarnessLogoView(descriptor: descriptor, size: 16 * scale)
        } else {
            Image(systemName: item.isMessage ? "text.bubble" : item.systemName)
                .font(.system(size: 13 * scale))
                .foregroundStyle(ParityTheme.text2)
        }
    }

    private var detail: String? {
        if item.isTask || item.isSetting || item.isNote {
            return item.date.map { L10n.format("%@ · %@", item.subtitle, MessageTimeText.day($0)) } ?? item.subtitle
        }
        return item.keys
    }
}
