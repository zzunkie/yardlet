import Foundation

struct ImportedTaskIndex {
    private let tasks: [SessionListFollow.IndexedSession: [SessionRecord]]

    init(_ sessions: [SessionRecord]) {
        var tasks: [SessionListFollow.IndexedSession: [SessionRecord]] = [:]
        for session in sessions {
            guard let id = session.providerSessionID else { continue }
            tasks[SessionListFollow.IndexedSession(harness: session.harness, providerSessionID: id), default: []]
                .append(session)
        }
        self.tasks = tasks
    }

    func task(for conversation: ImportableConversation, connection: ProviderConnection?) -> SessionRecord? {
        tasks[SessionListFollow.IndexedSession(harness: conversation.harness,
                                               providerSessionID: conversation.providerSessionID)]?
            .first { Self.holds($0, on: connection) }
    }

    static func holds(_ task: SessionRecord, on connection: ProviderConnection?) -> Bool {
        task.environmentScope == .native
            && (task.connection == connection
                || (task.harness == .claudeCode && ClaudeConversationStorage.isShared(task.connection, connection)))
    }
}
