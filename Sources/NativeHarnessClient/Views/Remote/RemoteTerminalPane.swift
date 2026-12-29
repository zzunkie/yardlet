import SwiftUI

struct RemoteTerminalPane: View {
    let workspace: TaskWorkspaceState
    let workspaceURL: URL
    let onClose: () -> Void
    let isInSidePanel: Bool
    let onAttachSelection: ((String, String) -> Void)?
    let keepsTerminals: Bool

    init(model: RemoteHostModel, taskID: String, workspaceURL: URL? = nil,
         onAttachSelection: ((String, String) -> Void)? = nil, onOpenLink: ((URL) -> Void)? = nil,
         isInSidePanel: Bool = false, onClose: @escaping () -> Void) {
        workspace = model.terminals.workspace(for: taskID, onOpenLink: onOpenLink)
        self.workspaceURL = workspaceURL ?? RemoteTerminalModel.placeholderFolder(for: taskID)
        self.onClose = onClose
        self.isInSidePanel = isInSidePanel
        self.onAttachSelection = onAttachSelection
        keepsTerminals = model.offersTerminalReattach
    }

    var body: some View {
        let _ = workspace.terminalRevision
        let session = workspace.terminal(in: workspaceURL, launch: .userLoginShell(), taskID: nil)
        VStack(spacing: 0) {
            TerminalPane(session: session, tabs: TerminalTabsContext(workspace: workspace, folder: session.workspaceURL,
                launch: .userLoginShell(), taskID: nil), onAttachSelection: onAttachSelection,
                isInSidePanel: isInSidePanel, onClose: onClose)
                .id(ObjectIdentifier(session))
            Text(keepsTerminals ? L10n.string("Terminals keep running on the host when this window closes or the connection drops.")
                 : L10n.string("Closing this window or losing the connection ends its terminals."))
                .font(.caption).foregroundStyle(.secondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12).padding(.vertical, 6)
        }
    }
}
