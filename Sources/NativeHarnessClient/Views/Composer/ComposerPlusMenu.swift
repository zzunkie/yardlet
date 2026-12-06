import AppKit
import SwiftUI

struct ComposerMenuEntry: Identifiable {
    enum Icon {
        case symbol(String)
        case connector(name: String, presetID: String?, sources: ConnectorIconSources)
    }

    enum Accessory {
        case none
        case submenu(hint: String?)
        case toggle(isOn: Bool, label: String)
        case button(String)
    }

    enum Tone {
        case secondary
        case warning
        case error
    }

    let id: String
    var title: String
    var subtitle: String? = nil
    var subtitleTone: Tone = .secondary
    var icon: Icon? = nil
    var accessory: Accessory = .none
    var startsGroup = false
    var groupTitle: String? = nil
    var action: (() -> Void)? = nil
    var accessibilityValue: String? = nil

    var opensList: Bool {
        if case .submenu = accessory { return true }
        return false
    }
}

struct ComposerMenuList: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let entries: [ComposerMenuEntry]
    var title: String? = nil
    var footnotes: [String] = []
    var width: CGFloat = 248
    var highlightsFirstRow = false
    var onBack: (() -> Void)? = nil
    let onDismiss: () -> Void

    @State private var highlighted: String?
    @FocusState private var isFocused: Bool

    private var choosable: [ComposerMenuEntry] { entries.filter { $0.action != nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title, let onBack {
                ComposerMenuBackHeader(title: title, onBack: onBack)
                Divider().padding(.horizontal, 6).padding(.vertical, 4)
            }
            ForEach(entries) { entry in
                if entry.startsGroup {
                    Divider().padding(.horizontal, 6).padding(.vertical, 4)
                }
                if let groupTitle = entry.groupTitle {
                    Text(groupTitle)
                        .font(.yardlet(.caption, scale: interfaceScale).weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.top, 2)
                        .padding(.bottom, 3)
                }
                ComposerMenuRow(entry: entry, isHighlighted: highlighted == entry.id)
                    .onHover { hovering in
                        if hovering, entry.action != nil {
                            highlighted = entry.id
                        } else if highlighted == entry.id {
                            highlighted = nil
                        }
                    }
            }
            ForEach(footnotes, id: \.self) { note in
                Text(note)
                    .font(.yardlet(.caption, scale: interfaceScale))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 8)
                    .padding(.top, 6)
            }
        }
        .padding(5)
        .frame(width: width, alignment: .leading)
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onMacKeyPress(.nextItem) { move(by: 1) }
        .onMacKeyPress(.previousItem) { move(by: -1) }
        .onMacKeyPress(.chooseItem) { choose() }
        .onMacKeyPress(.chooseItemSpace) { choose() }
        .onMacKeyPress(.rightItem) {
            guard let entry = highlightedEntry, entry.opensList else { return .ignored }
            entry.action?()
            return .handled
        }
        .onMacKeyPress(.leftItem) {
            guard let onBack else { return .ignored }
            onBack()
            return .handled
        }
        .onMacShortcutExit(perform: onDismiss)
        .onAppear {
            isFocused = true
            if highlightsFirstRow { highlighted = choosable.first?.id }
        }
    }

    private var highlightedEntry: ComposerMenuEntry? {
        choosable.first { $0.id == highlighted }
    }

    private func move(by step: Int) -> KeyPress.Result {
        let rows = choosable
        guard !rows.isEmpty else { return .ignored }
        guard let current = rows.firstIndex(where: { $0.id == highlighted }) else {
            highlighted = (step > 0 ? rows.first : rows.last)?.id
            return .handled
        }
        highlighted = rows[(current + step + rows.count) % rows.count].id
        return .handled
    }

    private func choose() -> KeyPress.Result {
        guard let entry = highlightedEntry, let action = entry.action else { return .ignored }
        action()
        return .handled
    }
}

struct ComposerMenuBackHeader: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let title: String
    let onBack: () -> Void

    var body: some View {
        Button(action: onBack) {
            HStack(spacing: 6) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 10 * interfaceScale, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                Text(title)
                    .font(.yardlet(.callout, scale: interfaceScale).weight(.semibold))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .parityPointer()
        .accessibilityLabel(L10n.string("Back"))
        .accessibilityValue(title)
    }
}

struct ComposerMenuRow: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let entry: ComposerMenuEntry
    var isHighlighted = false

    var body: some View {
        HStack(spacing: 8) {
            if let action = entry.action {
                Button(action: action) { label }
                    .buttonStyle(.plain)
                    .accessibilityLabel(entry.title)
                    .accessibilityValue(entry.accessibilityValue ?? entry.subtitle ?? "")
            } else {
                label
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel([entry.title, entry.accessibilityValue ?? entry.subtitle]
                        .compactMap { $0 }.joined(separator: ", "))
            }
            switch entry.accessory {
            case let .toggle(isOn, label):
                Toggle(label, isOn: Binding(get: { isOn }, set: { _ in entry.action?() }))
                    .labelsHidden()
                    .toggleStyle(.paritySwitch)
                    .controlSize(.mini)
            case let .button(title):
                Button(title) { entry.action?() }
                    .buttonStyle(.borderless)
                    .font(.yardlet(.caption, scale: interfaceScale).weight(.medium))
                    .foregroundStyle(ParityTheme.accent)
            case .none, .submenu:
                EmptyView()
            }
        }
        .font(.yardlet(.callout, scale: interfaceScale))
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, minHeight: entry.subtitle == nil ? 28 : 36, alignment: .leading)
        .background(isHighlighted ? ParityTheme.hoverFill : .clear, in: RoundedRectangle(cornerRadius: 6))
        .contentShape(RoundedRectangle(cornerRadius: 6))
        .modifier(MenuRowPointer(isChoosable: entry.action != nil))
        .accessibilityElement(children: .contain)
    }

    private var label: some View {
        HStack(spacing: 8) {
            icon
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.title)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let subtitle = entry.subtitle {
                    Text(subtitle)
                        .font(.yardlet(.caption, scale: interfaceScale))
                        .foregroundStyle(subtitleStyle)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if case let .submenu(hint) = entry.accessory {
                if let hint {
                    Text(hint)
                        .font(.yardlet(.caption, scale: interfaceScale))
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 9 * interfaceScale, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder private var icon: some View {
        switch entry.icon {
        case let .symbol(name)?:
            Image(systemName: name)
                .font(.system(size: 13 * interfaceScale))
                .foregroundStyle(.secondary)
                .frame(width: 18, height: 18)
        case let .connector(name, presetID, sources)?:
            ConnectorIcon(name: name, presetID: presetID, sources: sources, size: 20)
        case nil:
            EmptyView()
        }
    }

    private var subtitleStyle: AnyShapeStyle {
        switch entry.subtitleTone {
        case .secondary: AnyShapeStyle(.secondary)
        case .warning: AnyShapeStyle(.orange)
        case .error: AnyShapeStyle(.red)
        }
    }
}

private struct MenuRowPointer: ViewModifier {
    let isChoosable: Bool

    func body(content: Content) -> some View {
        if isChoosable { content.parityPointer() } else { content }
    }
}

enum ComposerPlusMenu {
    struct Actions {
        var addFiles: (() -> Void)?
        var addFolder: (() -> Void)?
        var openCommands: (() -> Void)?
        var openConnectors: (() -> Void)?
    }

    static func entries(carriesImages: Bool, connectors: ComposerConnectorList?,
                        actions: Actions) -> [ComposerMenuEntry] {
        var entries = [
            ComposerMenuEntry(id: "files",
                              title: carriesImages ? L10n.string("Add files or photos") : L10n.string("Add files"),
                              icon: .symbol("paperclip"), action: actions.addFiles)
        ]
        if let addFolder = actions.addFolder {
            entries.append(ComposerMenuEntry(id: "folder", title: L10n.string("Add folder"), icon: .symbol("folder"),
                                             action: addFolder))
        }
        let additions = entries.count
        if let openCommands = actions.openCommands {
            entries.append(ComposerMenuEntry(id: "commands", title: L10n.string("Slash commands"),
                                             icon: .symbol("slash.circle"), accessory: .submenu(hint: nil),
                                             action: openCommands))
        }
        if let connectors, let openConnectors = actions.openConnectors {
            entries.append(ComposerMenuEntry(id: "connectors", title: L10n.string("Connectors"),
                                             icon: .symbol("powerplug"), accessory: .submenu(hint: connectors.hint),
                                             action: openConnectors, accessibilityValue: connectors.hint))
        }
        if entries.count > additions { entries[additions].startsGroup = true }
        return entries
    }
}

@MainActor
enum ComposerFilePicker {
    static func chooseFiles(policy: HarnessComposerInputPolicy) -> [CodexUserInput]? {
        choose(folders: false).map { ComposerAttachmentIntake.chosenInputs($0, policy: policy) }
    }

    static func chooseFolders() -> [CodexUserInput]? {
        choose(folders: true).map(ComposerAttachmentIntake.chosenFolders)
    }

    private static func choose(folders: Bool) -> [URL]? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = !folders
        panel.canChooseDirectories = folders
        panel.allowsMultipleSelection = true
        panel.prompt = L10n.string("Add")
        return panel.runModal() == .OK ? panel.urls : nil
    }
}

struct ComposerConnectorsMenu: View {
    let list: ComposerConnectorList
    let onManage: (() -> Void)?
    var onAdd: (() -> Void)? = nil
    var onSwitch: ((UUID, Bool) -> Void)? = nil
    var onReconnect: ((UUID) -> Void)? = nil
    var onBack: (() -> Void)? = nil
    var highlightsFirstRow = false
    var onDismiss: () -> Void = {}

    var body: some View {
        ComposerMenuList(entries: Self.entries(list: list, onManage: onManage, onAdd: onAdd, onSwitch: onSwitch,
                                               onReconnect: onReconnect),
                         title: onBack == nil ? nil : L10n.string("Connectors"),
                         footnotes: Self.footnotes(list: list, switches: onSwitch != nil),
                         width: 300, highlightsFirstRow: highlightsFirstRow, onBack: onBack, onDismiss: onDismiss)
    }

    static func footnotes(list: ComposerConnectorList, switches: Bool) -> [String] {
        var notes: [String] = []
        if switches, list.rows.contains(where: { $0.state == .offInTask }) {
            notes.append(list.toolListFollowsNextTurn
                ? L10n.string("A connector turned off here stops at once; the task's tool list follows from its next turn.")
                : L10n.string("A connector turned off here stops at once; the task's tool list follows when it next starts or resumes."))
        }
        if list.rows.isEmpty {
            notes.append(L10n.string("No connectors yet."))
        }
        return notes
    }

    static func entries(list: ComposerConnectorList, onManage: (() -> Void)?, onAdd: (() -> Void)? = nil,
                        onSwitch: ((UUID, Bool) -> Void)?, onReconnect: ((UUID) -> Void)?) -> [ComposerMenuEntry] {
        var entries: [ComposerMenuEntry] = []
        if let onManage {
            entries.append(ComposerMenuEntry(id: "manage", title: L10n.string("Manage connectors"),
                                             icon: .symbol("wrench.and.screwdriver"), action: onManage))
        }
        if let onAdd {
            entries.append(ComposerMenuEntry(id: "add", title: L10n.string("Add connectors"),
                                             icon: .symbol("plus"), action: onAdd))
        }
        let yardlet = list.rows.filter { $0.source == .yardlet }
        let ordered = yardlet.filter { !$0.canReconnect } + yardlet.filter(\.canReconnect)
        for (index, row) in ordered.enumerated() {
            var entry = Self.entry(for: row, onSwitch: onSwitch, onReconnect: onReconnect)
            entry.startsGroup = index == 0 && !entries.isEmpty
            entries.append(entry)
        }
        let session = list.rows.filter { $0.source == .session }
        for (index, row) in session.enumerated() {
            var entry = Self.entry(for: row, onSwitch: nil, onReconnect: nil)
            if index == 0 {
                entry.startsGroup = !entries.isEmpty
                entry.groupTitle = L10n.string("The harness's own servers")
            }
            entries.append(entry)
        }
        return entries
    }

    private static func entry(for row: ComposerConnectorList.Row, onSwitch: ((UUID, Bool) -> Void)?,
                              onReconnect: ((UUID) -> Void)?) -> ComposerMenuEntry {
        var entry = ComposerMenuEntry(id: row.id, title: row.name, icon: .connector(name: row.name, presetID: row.presetID, sources: row.icons),
                                      accessibilityValue: row.statusText)
        switch row.state {
        case .connected, .offInTask:
            if row.source == .session { entry.subtitle = L10n.string("Connected") }
        case .pending:
            entry.subtitle = L10n.string("Connecting…")
        case .needsAuthentication:
            entry.subtitle = L10n.string("Needs sign-in")
            entry.subtitleTone = .warning
        case .failed:
            entry.subtitle = L10n.string("Error")
            entry.subtitleTone = .error
        case .disabled:
            entry.subtitle = L10n.string("Turned off for this project")
        case .notConnected:
            entry.subtitle = L10n.string("Not connected")
        case .harnessHasIt:
            entry.subtitle = L10n.string("Uses the harness's own server")
        case .yardletStandsIn:
            entry.subtitle = L10n.string("Uses Yardlet's connector")
        }
        if row.canReconnect, let id = row.connectorID, let onReconnect {
            entry.accessory = .button(row.reconnectTitle)
            entry.action = { onReconnect(id) }
        } else if row.isSwitchable, let id = row.connectorID, let onSwitch {
            let isOn = row.isOn
            entry.accessory = .toggle(isOn: isOn, label: L10n.format("Use %@ in this task", row.name))
            entry.action = { onSwitch(id, !isOn) }
        }
        return entry
    }
}
