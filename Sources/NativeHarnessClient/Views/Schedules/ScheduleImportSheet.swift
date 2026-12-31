import SwiftUI

struct ScheduleImportSheet: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let listing: ScheduleImportListing?
    let now: Date
    let onImport: ([ImportableSchedule]) -> Int
    let onDismiss: () -> Void

    @State private var selection: Set<String>
    @State private var importedCount: Int?
    @State private var highlighted: String?
    @FocusState private var isListFocused: Bool

    init(listing: ScheduleImportListing?, now: Date = Date(), selection: Set<String>? = nil, importedCount: Int? = nil,
         onImport: @escaping ([ImportableSchedule]) -> Int, onDismiss: @escaping () -> Void) {
        self.listing = listing
        self.now = now
        self.onImport = onImport
        self.onDismiss = onDismiss
        _selection = State(initialValue: selection ?? listing?.preselected(now: now) ?? [])
        _importedCount = State(initialValue: importedCount)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(L10n.string("Import Schedules from Other Apps")).font(.yardlet(.headline, scale: interfaceScale))
                Spacer()
                Button(L10n.string("Done"), action: onDismiss)
            }
            Text(L10n.string("Scheduled tasks in the Claude app and Codex automations. Importing copies them; the originals stay as they are."))
                .font(.yardlet(.callout, scale: interfaceScale)).foregroundStyle(.secondaryText)
            list
            if let importedCount { doneNote(importedCount) }
            footer
        }
        .padding(20)
        .frame(width: 720, height: 600)
        .modalInitialFocus($isListFocused)
        .modalKeyboardScope(dismiss: onDismiss)
        .onChange(of: listing) { _, listing in
            selection = listing?.preselected(now: now) ?? []
        }
    }

    @ViewBuilder private var list: some View {
        ScrollViewReader { proxy in
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                if let listing {
                    if listing.all.isEmpty {
                        Text(L10n.string("Neither the Claude app nor the Codex app has scheduled tasks on this Mac."))
                            .foregroundStyle(.secondaryText).padding(24).frame(maxWidth: .infinity)
                    }
                    section(L10n.string("Claude app"), listing.claude, listing: listing)
                    section(L10n.string("Codex app"), listing.codex, listing: listing)
                } else {
                    ProgressView().padding(24).frame(maxWidth: .infinity)
                }
            }
            .padding(.vertical, 4)
        }
        .frame(maxHeight: .infinity)
        .background(ParityTheme.elevated.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
        .focusable()
        .focusEffectDisabled()
        .focused($isListFocused)
        .accessibilityLabel(L10n.string("Import Schedules from Other Apps"))
        .modalListNavigation(listing.map { $0.claude + $0.codex }?.map(\.id) ?? [], selection: $highlighted, proxy: proxy,
                             toggle: toggle)
        }
    }

    private func toggle(_ id: String) {
        guard let listing, let item = listing.all.first(where: { $0.id == id }),
              listing.canChoose(item) else { return }
        if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
    }

    @ViewBuilder
    private func section(_ title: String, _ items: [ImportableSchedule], listing: ScheduleImportListing) -> some View {
        if !items.isEmpty {
            Text(title)
                .font(.yardlet(.caption, scale: interfaceScale).weight(.semibold))
                .foregroundStyle(.secondaryText)
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, 2)
                .accessibilityAddTraits(.isHeader)
            ForEach(items) { row($0, listing: listing) }
        }
    }

    private func row(_ item: ImportableSchedule, listing: ScheduleImportListing) -> some View {
        let imported = listing.isImported(item)
        let notes = listing.notes(on: item), detail = listing.detail(of: item, now: now)
        return HStack(alignment: .top, spacing: 10) {
            Toggle(item.name, isOn: Binding(
                get: { imported || selection.contains(item.id) },
                set: { value in
                    if value { selection.insert(item.id) } else { selection.remove(item.id) }
                }))
                .toggleStyle(.checkbox)
                .labelsHidden()
                .disabled(imported || !item.canImport)
            HarnessIdentityIcon(harness: item.harness)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(.system(size: 13 * interfaceScale, weight: .medium)).lineLimit(1)
                Text(detail)
                    .font(.system(size: 11 * interfaceScale)).foregroundStyle(.secondaryText).lineLimit(1).truncationMode(.middle)
                ForEach(notes, id: \.self) { note in
                    Text(note).font(.system(size: 11 * interfaceScale))
                        .foregroundStyle(imported ? ParityTheme.text2 : Color.warningTint).lineLimit(2)
                }
            }
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(highlighted == item.id ? ParityTheme.selectedFill : .clear, in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .id(item.id)
        .opacity(item.canImport || imported ? 1 : 0.6)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(([item.name, item.harness.displayName, detail] + notes).joined(separator: ", "))
        .help(item.name)
    }

    private func doneNote(_ count: Int) -> some View {
        Label {
            Text(L10n.format("Imported %lld.", Int64(count)) + " " + L10n.string(
                "To keep them from running twice, turn the originals off in the Claude app or the Codex app, or keep those apps closed. They run schedules only while they are open."))
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.circle").foregroundStyle(.warningTint)
        }
        .font(.yardlet(.callout, scale: interfaceScale))
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ParityTheme.subtleFill, in: RoundedRectangle(cornerRadius: 8))
    }

    private var footer: some View {
        let chosen = listing?.chosen(selection) ?? []
        return HStack(spacing: 10) {
            Text(L10n.format("%lld selected", Int64(chosen.count)))
                .font(.yardlet(.callout, scale: interfaceScale)).foregroundStyle(.secondaryText)
            Spacer()
            Button(L10n.string("Import")) {
                importedCount = onImport(chosen)
                selection = []
            }
            .modalConfirm()
            .disabled(chosen.isEmpty)
        }
    }
}
