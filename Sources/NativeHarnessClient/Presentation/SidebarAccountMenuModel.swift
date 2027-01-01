import Foundation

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

        var harness: HarnessKind? {
            if case let .accountUsage(harness) = self { harness } else { nil }
        }
    }

    struct Item: Equatable, Identifiable {
        let destination: Destination
        let title: String
        var systemName: String?
        var harness: HarnessKind?
        var help: String?
        var subtitle: String?
        var isEnabled = true

        var id: String { "\(destination)|\(title)" }
    }

    struct Section: Equatable, Identifiable {
        var title: String?
        let items: [Item]

        var id: String { title ?? items.first?.id ?? "" }
    }

    let sections: [Section]

    var items: [Item] { sections.flatMap(\.items) }

    func offering(_ isOffered: (Destination) -> Bool) -> SidebarAccountMenu {
        SidebarAccountMenu(sections: sections.compactMap { section in
            let items = section.items.filter { isOffered($0.destination) }
            return items.isEmpty ? nil : Section(title: section.title, items: items)
        })
    }

    static func make(
        settingsSections: [SettingsSection],
        usage: [MenuBarMenu.UsageAccount] = [],
        usageToday: String? = nil,
        updateIsWaiting: Bool = false,
        updateTitle: String? = nil,
        checksForUpdates: Bool = false,
        canCheckForUpdates: Bool = true,
        refreshing: Bool = false
    ) -> SidebarAccountMenu {
        var settings = [Item(destination: .settings, title: L10n.string("Settings…"), systemName: "gearshape")]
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
                Item(destination: .installUpdate, title: updateTitle ?? line.title, systemName: "arrow.down.circle")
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
}
