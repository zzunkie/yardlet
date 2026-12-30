import AppKit
import SwiftUI

extension SidebarAccountMenu.Item {
    var shortcut: KeyboardShortcut? { destination == .settings ? MacShortcut.settings.binding : nil }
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
    var activity: ActivityViewToggle? = nil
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
            if NewDesign.isOn, let activity = context.activity { SidebarActivityFooterButton(toggle: activity) }
            SidebarIconButton(systemName: "gearshape", title: L10n.string("Settings")) {
                context.onSelect(.settings)
            }
            if let sendFeedback {
                SidebarFeedbackButton { sendFeedback(.feedback(surface: surface)) }
            }
        }
    }
}

extension SidebarAccountIdentity {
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
                .foregroundStyle(isHovering ? AnyShapeStyle(.primary) : .secondaryText)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 9 * interfaceScale, weight: .semibold))
                .foregroundStyle(.tertiaryText)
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
                    .foregroundStyle(.secondaryText)
            } else {
                Text(initial)
                    .font(.system(size: 10.5 * interfaceScale, weight: .semibold))
                    .foregroundStyle(.secondaryText)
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
            .foregroundStyle(isHovering ? AnyShapeStyle(.primary) : .secondaryText)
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
                    .foregroundStyle(.tertiaryText)
            }
            Text(line.title)
                .font(.system(size: 13 * interfaceScale, weight: isWaiting ? .regular : .medium))
                .foregroundStyle(isWaiting ? .secondaryText : AnyShapeStyle(.primary))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            if !isWaiting {
                Image(systemName: "arrow.right")
                    .font(.system(size: 10 * interfaceScale, weight: .semibold))
                    .foregroundStyle(isHovering ? .secondaryText : .tertiaryText)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: SidebarAccountButton.height * interfaceScale)
        .contentShape(Rectangle())
        .background(isHovering ? ParityTheme.selectedFill : ParityTheme.hoverFill, in: SidebarMetrics.rowShape())
    }
}
