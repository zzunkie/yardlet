import Foundation

struct AccountHomeSharing: Identifiable {
    struct Section: Equatable {
        let title: String
        let names: [String]
        var note: String?
    }

    let connection: ProviderConnection
    let found: DiscoveredAccountHome?
    let plan: ClaudeAccountHome.Plan
    var id: String { connection.id }

    var title: String { L10n.string(found == nil ? "Share With the Default Folder" : "Add Account") }
    var linkAction: String? { plan.hasChanges ? L10n.string(found == nil ? "Make Links" : "Link and Add") : nil }
    var keepAction: String? { found == nil ? nil : L10n.string("Add As It Is") }

    func explanation(defaultFolder: URL) -> String {
        L10n.format("%@ keeps its conversations, settings, plugins and skills apart from the default folder (%@). Linking them lets tasks continue under either login, with one set of settings. Only links are made; nothing is copied, moved or deleted.",
                    Self.shown(URL(filePath: connection.homePath ?? "")), Self.shown(defaultFolder))
    }

    var sections: [Section] {
        [Section(title: L10n.string("Links to add"), names: plan.links),
         Section(title: L10n.string("Empty folders that become links"), names: plan.emptyFolders),
         Section(title: L10n.string("Kept as they are, because they have content"), names: plan.kept),
         Section(title: L10n.string("Linked elsewhere, kept as they are"), names: plan.linkedElsewhere),
         Section(title: L10n.string("Files this PC cannot link"), names: plan.unlinkable, note: Self.fileLinkNote)]
            .filter { !$0.names.isEmpty }
    }

    func ownConversations(defaultFolder: URL) -> String? {
        guard plan.keepsOwnConversations else { return nil }
        return L10n.format("This folder's own conversations (projects) stay apart, so its tasks cannot move to another account. To merge them, quit Claude Code everywhere, move the folders inside this folder's projects into %@, remove the empty projects folder, and share again. Yardlet does not move or delete them.",
                           Self.shown(defaultFolder.appending(path: "projects")))
    }

    static var fileLinkNote: String {
        L10n.string("Windows links single files only when Developer Mode is on. Until then this account has its own settings files, such as settings.json and CLAUDE.md.")
    }

    private static func shown(_ folder: URL) -> String { ProjectSidebarPresentation.abbreviatedPath(for: folder) }
}

@MainActor
extension ProviderConnectionStore {
    func sharing(of connection: ProviderConnection) -> AccountHomeSharing? {
        sharingPlan(for: connection).map { AccountHomeSharing(connection: connection, found: nil, plan: $0) }
    }

    func sharingChoice(for found: DiscoveredAccountHome) -> AccountHomeSharing? {
        guard let plan = sharingPlan(for: found.connection), plan.hasChanges || !plan.sharesConversations else { return nil }
        return AccountHomeSharing(connection: found.connection, found: found, plan: plan)
    }

    func finish(_ sharing: AccountHomeSharing, links: Bool) throws {
        if let found = sharing.found { try add(found) }
        if links { try share(sharing.connection, plan: sharing.plan) }
    }

    func canOfferSharing(_ choice: AccountChoice) -> Bool {
        choice.connection != nil && choice.harness == .claudeCode && !sharesConversationsWithDefaultLogin(choice)
    }

    func foundAccounts(harnesses: [HarnessKind], search: String) -> [DiscoveredAccountHome] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return discoveredHomes.filter {
            harnesses.contains($0.harness)
                && (query.isEmpty || ($0.title + " " + $0.subtitle).localizedCaseInsensitiveContains(query))
        }
    }
}
