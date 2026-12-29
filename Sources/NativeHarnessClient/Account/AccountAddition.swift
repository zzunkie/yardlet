import Foundation

@MainActor
struct AccountAddition {
    struct Provider: Identifiable, Equatable, Sendable {
        let id: String
        let title: String
    }

    static let piProviders = [
        Provider(id: "anthropic", title: "Anthropic"), Provider(id: "openai-codex", title: "OpenAI / ChatGPT"),
        Provider(id: "github-copilot", title: "GitHub Copilot"), Provider(id: "openai", title: "OpenAI API"),
        Provider(id: "google", title: "Google Gemini"), Provider(id: "openrouter", title: "OpenRouter")
    ]

    static func providers(toConnect choice: AccountChoice) -> [Provider] {
        guard choice.harness == .pi, choice.connection?.providerID == nil else { return [] }
        let chosen = choice.snapshot?.providerID.map { Provider(id: $0, title: $0) }
        return piProviders + [chosen].compactMap { $0 }.filter { chosen in !piProviders.contains { $0.id == chosen.id } }
    }

    static func connection(signingInTo provider: String?, for harness: HarnessKind,
                           _ connection: ProviderConnection?) -> ProviderConnection? {
        guard harness == .pi, provider != nil || connection?.providerID == nil,
              let provider = provider ?? HarnessAccountBroker.piConfiguredProvider(homePath: connection?.homePath)
        else { return connection }
        return ProviderConnection(id: connection?.id ?? "pi-configured", name: connection?.name ?? "Pi", harness: .pi,
                                  providerID: provider, homePath: connection?.homePath, credentialSelector: nil)
    }

    var harness: HarnessKind
    var name = ""
    var providerID = ""
    var home: URL?

    static func harnesses(runtimeSelections: RuntimeSelectionStore) -> [HarnessKind] {
        HarnessCatalog.builtIns.map(\.id).filter {
            HarnessConnectionCapabilities.capabilities(for: $0).supportsSeparateHome && runtimeSelections.knownURL(for: $0) != nil
        }
    }

    var takesProvider: Bool { harness == .pi }

    func isFor(_ harness: HarnessKind) -> Bool { self.harness == harness }

    var linkNote: String? {
        harness == .claudeCode && home == nil && !FileLinks.linksFiles ? AccountHomeSharing.fileLinkNote : nil
    }

    func canAdd(runtimeSelections: RuntimeSelectionStore) -> Bool {
        runtimeSelections.knownURL(for: harness) != nil && !(takesProvider && providerID.isEmpty && home == nil)
    }

    func save(to store: ProviderConnectionStore) throws -> ProviderConnection {
        let root = try home ?? store.makeAccountHome(for: harness)
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return try store.add(name: label.isEmpty ? harness.displayName : label, harness: harness, home: root,
                             providerID: takesProvider && !providerID.isEmpty ? providerID : nil)
    }

    static func use(_ choice: AccountChoice, in store: ProviderConnectionStore,
                    runtimeSelections: RuntimeSelectionStore,
                    while isWanted: @MainActor () -> Bool = { true }) async -> Bool {
        if let id = choice.connection?.id {
            guard let connection = store.connections.first(where: { $0.id == id }) else { return false }
            return await select(connection, in: store, runtimeSelections: runtimeSelections, while: isWanted)
        }
        store.selection[choice.harness] = nil
        return true
    }

    static func select(_ connection: ProviderConnection, in store: ProviderConnectionStore,
                       runtimeSelections: RuntimeSelectionStore,
                       while isWanted: @MainActor () -> Bool = { true }) async -> Bool {
        await store.inspectRegistrations(for: connection.harness, runtimeSelections: runtimeSelections)
        guard store.connections.contains(connection), isWanted() else { return false }
        store.selection[connection.harness] = store.startConnection(connection)?.id
        return true
    }
}
