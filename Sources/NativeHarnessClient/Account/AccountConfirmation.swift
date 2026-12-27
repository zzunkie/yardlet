import Foundation

enum AccountRemoval: Hashable {
    case fromList
    case signOutAndDelete
}

struct AccountConfirmation: Equatable {
    let title: String
    let message: String
    let action: String

    @MainActor
    static func removal(_ kind: AccountRemoval, of connection: ProviderConnection, tasks: Int,
                        store: ProviderConnectionStore) -> AccountConfirmation {
        let name = store.displayName(of: connection)
        switch kind {
        case .fromList:
            return AccountConfirmation(
                title: L10n.format("Remove %@ from the List?", name),
                message: tasks == 0 ? L10n.string("The login and its folder stay.")
                    : L10n.counted(
                        tasks, "The login and its folder stay. The %lld task on this account goes on in that folder as before.",
                        "The login and its folder stay. The %lld tasks on this account go on in that folder as before."),
                action: L10n.string("Remove from List"))
        case .signOutAndDelete:
            let title = L10n.format("Sign Out of %@ and Delete It?", name)
            guard tasks == 0 else {
                return AccountConfirmation(title: title, message: L10n.counted(
                    tasks,
                    "%lld task on this account uses its folder, so deleting it would stop it. Remove the account from the list instead; the folder stays.",
                    "%lld tasks on this account use its folder, so deleting it would stop them. Remove the account from the list instead; the folder stays."), action: L10n.string("Remove from List"))
            }
            return AccountConfirmation(
                title: title,
                message: deletion(keepsConversations: store.keepsConversationsInDefaultFolder(connection)),
                action: L10n.string("Sign Out and Delete"))
        }
    }

    private static func deletion(keepsConversations: Bool) -> String {
        #if os(Windows)
        L10n.string(keepsConversations
            ? "The folder Yardlet made for this account goes to the Recycle Bin. Conversations stay in the default folder."
            : "The folder Yardlet made for this account goes to the Recycle Bin, with the conversations kept only there.")
        #else
        L10n.string(keepsConversations
            ? "The folder Yardlet made for this account goes to the Trash. Conversations and settings stay in the default folder."
            : "The folder Yardlet made for this account goes to the Trash, with the conversations kept only there.")
        #endif
    }

    static func performed(_ kind: AccountRemoval, tasks: Int) -> AccountRemoval {
        kind == .signOutAndDelete && tasks == 0 ? .signOutAndDelete : .fromList
    }

    static func signOut(of harness: HarnessKind, signsInAfter: Bool) -> AccountConfirmation {
        let usesProvider = AccountConnectionPresentation.usesProviderLanguage(harness)
        let action = AccountConnectionPresentation.disconnectAction(for: harness)
        if signsInAfter {
            return AccountConfirmation(
                title: L10n.string("Sign in with another account?"),
                message: L10n.string("The selected CLI will remove its own stored account credentials, then open its sign-in."),
                action: action)
        }
        return AccountConfirmation(
            title: L10n.string(usesProvider ? "Disconnect provider?" : "Sign out?"),
            message: L10n.string(usesProvider ? "The selected CLI will remove its own stored provider credentials."
                : "The selected CLI will remove its own stored account credentials."),
            action: action)
    }
}
