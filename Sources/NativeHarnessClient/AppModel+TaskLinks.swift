import Foundation

extension AppModel {
    func task(linkedBy link: TaskLink) async -> SessionRecord? {
        switch link {
        case let .task(id), let .conversation(id):
            return store.sessions.first { $0.id == id } ?? task(providerSessionID: id.uuidString)
        case let .codexThread(id):
            return task(providerSessionID: id, harness: .codex)
        case let .claudeDesktopSession(id):
            let root = claudeDesktopSessionsRoot
            let cliSessionID = await Task.detached(priority: .userInitiated) {
                ClaudeDesktopSessionCatalog.session(desktopSessionID: id, in: root)?.cliSessionID
            }.value
            return cliSessionID.flatMap { task(providerSessionID: $0, harness: .claudeCode) }
        }
    }

    private func task(providerSessionID: String, harness: HarnessKind? = nil) -> SessionRecord? {
        let id = providerSessionID.lowercased()
        return store.sessions.first { session in
            (harness == nil || session.harness == harness) && session.providerSessionID?.lowercased() == id
        }
    }
}
