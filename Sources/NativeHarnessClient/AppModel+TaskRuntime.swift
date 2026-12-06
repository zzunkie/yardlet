import Foundation

extension AppModel {
    func runtime(of session: SessionRecord) -> URL {
        runtimeSelections.selectedURL(for: session.harness) ?? session.runtimeExecutableURL
    }

    func sessionWithCurrentRuntime(_ session: SessionRecord) async -> SessionRecord {
        let current = runtime(of: session).standardizedFileURL
        guard current != session.runtimeExecutableURL, handlesBySessionID[session.id] == nil,
              let updated = try? await store.updateRuntimeExecutable(id: session.id, to: current)
        else { return session }
        return updated
    }

    func runtimeKey(of session: SessionRecord) -> HarnessRegistry.Key {
        HarnessRegistry.Key(harness: session.harness, executableURL: runtime(of: session),
                            environmentScope: session.environmentScope, connection: session.connection)
    }

    func branchKey(of session: SessionRecord) -> HarnessRegistry.Key {
        guard let known = runtimeSelections.knownURL(for: session.harness) else {
            return HarnessRegistry.Key(harness: session.harness, executableURL: session.runtimeExecutableURL,
                                       environmentScope: session.environmentScope, connection: session.connection)
        }
        return HarnessRegistry.Key(harness: session.harness, executableURL: known,
                                   environmentScope: session.environmentScope, connection: session.connection)
    }

    func registryAdapter(for session: SessionRecord) async -> any HarnessAdapter {
        await registry.adapter(for: runtimeKey(of: session))
    }

    func startedExecutable(of session: SessionRecord) async -> URL {
        await registry.startedExecutable(for: session.harness, requested: runtime(of: session))
    }
}
