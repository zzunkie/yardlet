import Foundation

extension RemoteTerminalModel {
    static func placeholderFolder(for taskID: String) -> URL {
        URL(string: "yardlet-remote://terminal/" + taskID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)!)!
    }

    func workspace(for taskID: String, onOpenLink: ((URL) -> Void)? = nil) -> TaskWorkspaceState {
        let state = workspaces[taskID] ?? TaskWorkspaceState()
        state.terminalFactory = { [weak self, weak state] folder, launch, _ in
            let stream = self?.makeStream(taskID: taskID) ?? RemoteTerminalStream(owner: nil, taskID: taskID)
            let session = NativeTerminalSession(workspaceURL: folder, launch: launch, hosting: RemoteTerminalHosting(stream: stream))
            session.markRemoteOrigin()
            session.onOpenLink = onOpenLink
            session.onExit = { [weak session] _ in
                Task { @MainActor in
                    if let session, !session.hasVisiblePanel { session.end() }
                }
            }
            session.onStop = { [weak self, weak state] in
                Task { @MainActor in
                    if let state, state.terminals.isEmpty, self?.workspaces[taskID] === state {
                        self?.workspaces[taskID] = nil
                    }
                }
            }
            return session
        }
        for session in state.terminals { session.onOpenLink = onOpenLink }
        workspaces[taskID] = state
        return state
    }
}
