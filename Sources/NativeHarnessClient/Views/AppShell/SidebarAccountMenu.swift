import AppKit
import SwiftUI

struct SidebarAccountMenu: Equatable {
    enum Destination: Hashable, Sendable {
        case settings
        case settingsSection(SettingsSection)
        case accountUsage(HarnessKind)
        case usage
        case addAccount
        case archivedTasks
        case taskResourceUsage
        case importConversation
        case importFromOtherApps
        case refreshFromOtherApps
        case installUpdate
        case checkForUpdates
        case updateWaiting
        case cancelUpdateWait
    }

    struct Item: Equatable, Identifiable {
        let destination: Destination
        let title: String
        var systemName: String?
        var harness: HarnessKind?
        var help: String?
        var subtitle: String?
        var shortcut: KeyboardShortcut?
        var isEnabled = true

        var id: String { "\(destination)|\(title)" }

        static func == (lhs: Item, rhs: Item) -> Bool {
            lhs.destination == rhs.destination && lhs.title == rhs.title && lhs.systemName == rhs.systemName
                && lhs.harness == rhs.harness && lhs.help == rhs.help && lhs.subtitle == rhs.subtitle
                && lhs.isEnabled == rhs.isEnabled
                && lhs.shortcut?.key == rhs.shortcut?.key && lhs.shortcut?.modifiers == rhs.shortcut?.modifiers
        }
    }

    struct Section: Equatable, Identifiable {
        var title: String?
        let items: [Item]

        var id: String { title ?? items.first?.id ?? "" }
    }

    let sections: [Section]

    var items: [Item] { sections.flatMap(\.items) }

    static func make(
        settingsSections: [SettingsSection],
        usage: [MenuBarMenu.UsageAccount] = [],
        usageToday: String? = nil,
        updateIsWaiting: Bool = false,
        checksForUpdates: Bool = false,
        canCheckForUpdates: Bool = true,
        refreshing: Bool = false
    ) -> SidebarAccountMenu {
        var settings = [Item(destination: .settings, title: L10n.string("Settings…"), systemName: "gearshape",
                             shortcut: MacShortcut.settings.binding)]
        for section in [SettingsSection.accounts, .connectors, .remote, .harnesses]
        where settingsSections.contains(section) {
            settings.append(Item(destination: .settingsSection(section), title: section.title,
                                 systemName: section.systemName))
        }
        var sections = [Section(items: settings)]
        if settingsSections.contains(.accounts) {
            let today = usageToday.flatMap { line in settingsSections.contains(.usage)
                ? [Item(destination: .settingsSection(.usage), title: line, systemName: "chart.bar.xaxis")] : nil } ?? []
            let addAccount = Item(destination: .addAccount, title: L10n.string("Add account…"),
                                  systemName: "person.badge.plus")
            if usage.isEmpty {
                sections.append(Section(items: [
                    Item(destination: .usage, title: L10n.string("Usage"),
                         systemName: "gauge.with.dots.needle.67percent"),
                ] + today + [addAccount]))
            } else {
                sections.append(Section(title: L10n.string("Usage"), items: today + usage.map {
                    Item(destination: .accountUsage($0.harness), title: $0.line, harness: $0.harness, help: $0.help,
                         subtitle: $0.detail.isEmpty ? nil : $0.detail)
                } + [addAccount]))
            }
        }
        sections.append(Section(items: [
            Item(destination: .archivedTasks, title: L10n.string("Archived tasks"), systemName: "archivebox"),
            Item(destination: .taskResourceUsage, title: L10n.string("Task Resource Usage"), systemName: "cpu"),
        ]))
        sections.append(Section(items: [
            Item(destination: .importConversation, title: L10n.string("Import conversation…"),
                 systemName: "square.and.arrow.down"),
            Item(destination: .importFromOtherApps, title: L10n.string("Import Conversations from Other Apps…"),
                 systemName: "square.and.arrow.down.on.square"),
            Item(destination: .refreshFromOtherApps,
                 title: refreshing ? L10n.string("Refreshing from the Claude App and Codex…")
                     : L10n.string("Refresh from the Claude App and Codex"),
                 systemName: "arrow.clockwise",
                 help: L10n.string("Brings in conversations started there and follows what was archived there"),
                 isEnabled: !refreshing),
        ]))
        sections.append(Section(items: YardletUpdateMenu.items(isWaiting: updateIsWaiting,
                                                               checksForUpdates: checksForUpdates).map { line in
            switch line {
            case .install:
                Item(destination: .installUpdate, title: line.title, systemName: "arrow.down.circle")
            case .checkForUpdates:
                Item(destination: .checkForUpdates, title: line.title, systemName: "arrow.down.circle",
                     isEnabled: line.isEnabled(canCheckForUpdates: canCheckForUpdates))
            case .waiting:
                Item(destination: .updateWaiting, title: line.title, systemName: "clock", help: line.help,
                     isEnabled: false)
            case .cancelWaiting:
                Item(destination: .cancelUpdateWait, title: line.title, systemName: "xmark.circle")
            }
        }))
        return SidebarAccountMenu(sections: sections)
    }
}

struct SidebarAccountMenuContext {
    var identity = SidebarAccountIdentity(fullName: nil, userName: nil)
    var settingsSections: [SettingsSection] = SettingsSection.available(hasAccounts: true, hasConnectors: false)
    var usage: () -> [MenuBarMenu.UsageAccount] = { [] }
    var usageToday: () -> String? = { nil }
    var checkUsage: @MainActor () async -> Void = {}
    var updateIsWaiting: () -> Bool = { false }
    var checksForUpdates = false
    var canCheckForUpdates: () -> Bool = { true }
    var refreshing: () -> Bool = { false }
    var update: () -> MenuBarMenu.UpdateLine? = { nil }
    var onSelect: (SidebarAccountMenu.Destination) -> Void = { _ in }

    func menu() -> SidebarAccountMenu {
        SidebarAccountMenu.make(settingsSections: settingsSections, usage: usage(),
                                usageToday: usageToday(), updateIsWaiting: updateIsWaiting(), checksForUpdates: checksForUpdates,
                                canCheckForUpdates: canCheckForUpdates(), refreshing: refreshing())
    }
}

@MainActor
final class SidebarAccountMenuController: NSObject {
    let menu: NSMenu
    private var content: SidebarAccountMenu
    private let onSelect: (SidebarAccountMenu.Destination) -> Void

    init(content: SidebarAccountMenu, onSelect: @escaping (SidebarAccountMenu.Destination) -> Void) {
        self.content = content
        self.onSelect = onSelect
        menu = NSMenu(title: L10n.string("Settings"))
        super.init()
        menu.autoenablesItems = false
        menu.items = items()
    }

    func update(to content: SidebarAccountMenu) {
        self.content = content
        menu.update(to: items())
    }

    private func items() -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        for section in content.sections {
            if !items.isEmpty { items.append(.separator()) }
            if let title = section.title { items.append(.sectionHeader(title: title)) }
            items += section.items.map(menuItem)
        }
        return items
    }

    private func menuItem(_ item: SidebarAccountMenu.Item) -> NSMenuItem {
        let menuItem = NSMenuItem(title: item.title, action: #selector(choose(_:)), keyEquivalent: "")
        menuItem.target = self
        menuItem.representedObject = SidebarAccountMenuChoice(item.destination)
        if let shortcut = item.shortcut {
            menuItem.keyEquivalent = String(shortcut.key.character)
            menuItem.keyEquivalentModifierMask = shortcut.modifiers.shortcutFlags
        }
        if let harness = item.harness {
            menuItem.image = MenuBarItemMarks.harness(harness)
        } else if let systemName = item.systemName {
            menuItem.image = NSImage(systemSymbolName: systemName, accessibilityDescription: nil)
        }
        if let subtitle = item.subtitle { menuItem.subtitle = subtitle }
        menuItem.toolTip = item.help
        menuItem.isEnabled = item.isEnabled
        return menuItem
    }

    @objc func choose(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? SidebarAccountMenuChoice else { return }
        let onSelect = onSelect
        DispatchQueue.main.async { onSelect(choice.destination) }
    }

    func popUp(above view: NSView) {
        let gap: CGFloat = 6
        let height = menu.size.height
        let top = view.isFlipped ? -gap - height : view.bounds.maxY + gap + height
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: top), in: view)
    }
}

final class SidebarAccountMenuChoice: NSObject {
    let destination: SidebarAccountMenu.Destination
    init(_ destination: SidebarAccountMenu.Destination) { self.destination = destination }
}

@MainActor
final class SidebarAccountMenuAnchor {
    weak var view: NSView?
}

private struct SidebarAccountMenuAnchorView: NSViewRepresentable {
    let anchor: SidebarAccountMenuAnchor

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        anchor.view = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        anchor.view = nsView
    }
}

struct SidebarFooter: View {
    let context: SidebarAccountMenuContext
    @Environment(\.yardletSendFeedback) private var sendFeedback
    @Environment(\.yardletFeedbackSurface) private var surface

    var body: some View {
        HStack(spacing: 2) {
            SidebarAccountButton(context: context)
            SidebarIconButton(systemName: "gearshape", title: L10n.string("Settings")) {
                context.onSelect(.settings)
            }
            if let sendFeedback {
                SidebarFeedbackButton { sendFeedback(.feedback(surface: surface)) }
            }
        }
    }
}

struct SidebarAccountIdentity: Equatable, Sendable {
    let name: String
    let initial: String

    init(fullName: String?, userName: String?) {
        let candidates = [fullName, userName].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let name = candidates.first(where: { !$0.isEmpty }) {
            self.name = name
            initial = name.first.map { String($0).uppercased() } ?? ""
        } else {
            name = L10n.string("Settings")
            initial = ""
        }
    }

    static func current() -> SidebarAccountIdentity {
#if DEBUG
        if CommandLine.arguments.contains(where: { $0.hasPrefix("--ui-fixture") }) || NSClassFromString("XCTestCase") != nil {
            return fixture
        }
#endif
        return SidebarAccountIdentity(fullName: NSFullUserName(), userName: NSUserName())
    }

#if DEBUG
    static let fixture = SidebarAccountIdentity(fullName: "Jordan Park", userName: "jordan")
#endif
}

struct SidebarAccountButton: View {
    let context: SidebarAccountMenuContext
    @State private var isHovering = false
    @State private var anchor = SidebarAccountMenuAnchor()

    static let height: CGFloat = 32
    static let markSize: CGFloat = 20

    var body: some View {
        Button(action: open) {
            SidebarAccountButtonLabel(identity: context.identity, isHovering: isHovering)
        }
        .buttonStyle(.plain)
        .background(SidebarAccountMenuAnchorView(anchor: anchor))
        .parityPointer()
        .onHover { isHovering = $0 }
        .help(context.identity.name)
        .accessibilityLabel(L10n.format("Account menu, %@", context.identity.name))
    }

    private func open() {
        guard let view = anchor.view else { return }
        let controller = SidebarAccountMenuController(content: context.menu(), onSelect: context.onSelect)
        Task { [weak controller, context] in
            await context.checkUsage()
            controller?.update(to: context.menu())
        }
        controller.popUp(above: view)
    }
}

struct SidebarAccountButtonLabel: View {
    let identity: SidebarAccountIdentity
    var isHovering = false
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        HStack(spacing: 0) {
            SidebarAccountMark(initial: identity.initial)
                .frame(width: SidebarMetrics.gutterWidth)
            Text(identity.name)
                .font(.system(size: 13 * interfaceScale))
                .foregroundStyle(isHovering ? .primary : .secondary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 9 * interfaceScale, weight: .semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.trailing, 8)
        .frame(height: SidebarAccountButton.height * interfaceScale)
        .contentShape(Rectangle())
        .background(isHovering ? ParityTheme.hoverFill : .clear, in: SidebarMetrics.rowShape())
    }
}

struct SidebarAccountMark: View {
    let initial: String
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        let size = SidebarAccountButton.markSize * interfaceScale
        ZStack {
            Circle().fill(Color.primary.opacity(0.1))
            if initial.isEmpty {
                Image(systemName: "person.fill")
                    .font(.system(size: 10 * interfaceScale, weight: .medium))
                    .foregroundStyle(.secondary)
            } else {
                Text(initial)
                    .font(.system(size: 10.5 * interfaceScale, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct SidebarFeedbackButton: View {
    var height: CGFloat = SidebarAccountButton.height
    let action: () -> Void

    var body: some View {
        SidebarIconButton(systemName: "bubble.left", title: L10n.string("Send Feedback"), height: height,
                          action: action)
    }
}

struct SidebarIconButton: View {
    let systemName: String
    let title: String
    var height: CGFloat = SidebarAccountButton.height
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            SidebarIconButtonLabel(systemName: systemName, height: height, isHovering: isHovering)
        }
        .buttonStyle(.plain)
        .parityPointer()
        .onHover { isHovering = $0 }
        .help(title)
        .accessibilityLabel(title)
    }
}

struct SidebarIconButtonLabel: View {
    let systemName: String
    var height: CGFloat = SidebarAccountButton.height
    var isHovering = false
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 13 * interfaceScale))
            .foregroundStyle(isHovering ? .primary : .secondary)
            .frame(width: 30 * interfaceScale, height: height * interfaceScale)
            .contentShape(Rectangle())
            .background(isHovering ? ParityTheme.hoverFill : .clear, in: SidebarMetrics.rowShape())
            .fixedSize()
    }
}

struct SidebarUpdateStrip: View {
    let line: MenuBarMenu.UpdateLine
    let onRestart: () -> Void
    @State private var isHovering = false

    var body: some View {
        if line == .waiting {
            SidebarUpdateStripLabel(line: line)
                .help(line.help)
                .accessibilityElement(children: .combine)
        } else {
            Button(action: onRestart) {
                SidebarUpdateStripLabel(line: line, isHovering: isHovering)
            }
            .buttonStyle(.plain)
            .parityPointer()
            .onHover { isHovering = $0 }
            .help(line.help)
        }
    }
}

struct SidebarUpdateStripLabel: View {
    let line: MenuBarMenu.UpdateLine
    var isHovering = false
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        let isWaiting = line == .waiting
        HStack(spacing: 6) {
            if isWaiting {
                Image(systemName: "clock")
                    .font(.system(size: 11 * interfaceScale, weight: .medium))
                    .foregroundStyle(.tertiary)
            }
            Text(line.title)
                .font(.system(size: 13 * interfaceScale, weight: isWaiting ? .regular : .medium))
                .foregroundStyle(isWaiting ? .secondary : .primary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            if !isWaiting {
                Image(systemName: "arrow.right")
                    .font(.system(size: 10 * interfaceScale, weight: .semibold))
                    .foregroundStyle(isHovering ? .secondary : .tertiary)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: SidebarAccountButton.height * interfaceScale)
        .contentShape(Rectangle())
        .background(isHovering ? ParityTheme.selectedFill : ParityTheme.hoverFill, in: SidebarMetrics.rowShape())
    }
}
