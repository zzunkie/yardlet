import Foundation

enum HarnessCenterFilter: String, CaseIterable, Identifiable {
    case all, connected, attention
    var id: Self { self }
    var title: String {
        switch self {
        case .all: L10n.string("All harnesses")
        case .connected: L10n.string("Connected")
        case .attention: L10n.string("Needs setup")
        }
    }
    var installTitle: String {
        switch self {
        case .all: L10n.string("All")
        case .connected: L10n.string("Installed")
        case .attention: L10n.string("Not installed")
        }
    }
}

enum HarnessCenterListingProjection {
    @MainActor
    static func installs(query: String, filter: HarnessCenterFilter, withTasks: Set<HarnessKind>,
                         store: ProviderConnectionStore, runtimeSelections: RuntimeSelectionStore) -> [HarnessDescriptor] {
        let withAccounts = Set(store.connections.map(\.harness))
            .union(store.defaultSnapshots.values.filter { $0.state == .signedIn }.map(\.harness))
        return HarnessCatalog.builtIns.filter { descriptor in
            let isInstalled = runtimeSelections.knownURL(for: descriptor.id) != nil
            return isListed(descriptor, installed: isInstalled, hasAccounts: withAccounts.contains(descriptor.id),
                            hasTasks: withTasks.contains(descriptor.id))
                && matches(descriptor, snapshot: store.defaultSnapshots[descriptor.id], query: query, filter: .all)
                && (filter == .all || (filter == .connected) == isInstalled)
        }
    }

    static func isListed(_ descriptor: HarnessDescriptor, installed: Bool, hasAccounts: Bool, hasTasks: Bool) -> Bool {
        (!descriptor.isLegacy && descriptor.isPrimaryCodingHarness) || installed || hasAccounts || hasTasks
    }

    static func matches(
        _ descriptor: HarnessDescriptor,
        snapshot: HarnessAccountSnapshot?,
        query: String,
        filter: HarnessCenterFilter
    ) -> Bool {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.isEmpty || descriptor.displayName.localizedStandardContains(query)
                || descriptor.id.rawValue.localizedStandardContains(query) else { return false }
        switch filter {
        case .all: return true
        case .connected: return snapshot?.state == .signedIn
        case .attention:
            return snapshot.map { [.signedOut, .actionRequired, .unavailable].contains($0.state) } ?? false
        }
    }
}
