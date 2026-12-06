import Foundation

struct AccountChoice: Identifiable, Equatable {
    let harness: HarnessKind
    let connection: ProviderConnection?
    var snapshot: HarnessAccountSnapshot?
    var duplicateOf: String?

    static var duplicateGuidance: String {
        L10n.string("This sign-in is already listed. Remove the extra connection to keep its folder and tasks.")
    }

    var knownLabel: String? = nil
    var knownOrganization: String? = nil

    init(harness: HarnessKind, connection: ProviderConnection?, snapshot: HarnessAccountSnapshot?,
         knownLabel: String? = nil, knownOrganization: String? = nil) {
        self.harness = harness
        self.connection = connection
        self.snapshot = snapshot
        self.knownLabel = knownLabel
        self.knownOrganization = knownOrganization
    }

    init(harness: HarnessKind, connection: ProviderConnection?, snapshot: HarnessAccountSnapshot?,
         known: RememberedAccount?) {
        self.init(harness: harness, connection: connection, snapshot: snapshot,
                  knownLabel: known?.label, knownOrganization: known?.organization)
    }

    var id: String { connection?.id ?? Self.nativeID(for: harness) }
    static func nativeID(for harness: HarnessKind) -> String { "native:\(harness.rawValue)" }
    var title: String {
        reportedLabel ?? knownLabel ?? identity.displayLabel
    }
    private var reportedLabel: String? {
        guard let label = snapshot?.accountLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty
        else { return nil }
        return label
    }
    var signInEmail: String? { reportedLabel ?? knownLabel }
    var fullTitle: String {
        organizationTitle.map { "\(title) (\($0))" } ?? title
    }
    var organizationTitle: String? {
        AccountIdentityProjection.organizationTitle(organization, of: signInEmail)
    }

    var organization: String? {
        reportedLabel == nil && knownLabel != nil ? knownOrganization : snapshot?.accountOrganization
    }
    var composerTitle: String {
        guard canSelect else { return status }
        if snapshot == nil, knownLabel == nil, connection == nil { return L10n.string("Checking account…") }
        if snapshot?.state == .unknown, snapshot?.accountLabel != nil { return status }
        return title
    }
    var connectionTitle: String {
        guard let connection, !connection.hasAutomaticName,
              connection.name.caseInsensitiveCompare(identity.displayLabel) != .orderedSame,
              connection.name.caseInsensitiveCompare(title) != .orderedSame else { return harness.displayName }
        return connection.name
    }
    var folderName: String? {
        guard let path = connection?.homePath, !path.isEmpty else { return nil }
        let url = URL(filePath: path)
        let name = url.lastPathComponent
        let parent = url.deletingLastPathComponent().lastPathComponent
        if name == harness.rawValue, UUID(uuidString: parent) != nil { return String(parent.prefix(8)) }
        return UUID(uuidString: name) != nil ? String(name.prefix(8)) : name
    }
    var subtitle: String {
        let provider = connection?.providerID ?? snapshot?.providerID
        guard let provider else { return harness.displayName }
        return "\(harness.displayName) · \(ProviderConnection.providerDisplayName(provider))"
    }
    var quotas: [AccountUsageMetric] {
        duplicateOf != nil || snapshot?.state == .paymentRequired ? [] : snapshot?.usage.filter { $0.evidence == .exactQuota } ?? []
    }
    var needsProvider: Bool { harness == .pi && snapshot?.state == .unknown && snapshot?.providerID == nil && connection?.providerID == nil }
    var canSelect: Bool {
        duplicateOf == nil && snapshot?.state != .unavailable && snapshot?.state != .actionRequired && snapshot?.state != .paymentRequired
    }
    var needsLogin: Bool { needsProvider || snapshot?.state == .signedOut || snapshot?.state == .actionRequired }
    var status: String {
        if duplicateOf != nil { return L10n.string("Duplicate sign-in") }
        guard let snapshot else { return L10n.string("Checking account…") }
        switch snapshot.state {
        case .signedIn: return L10n.string("Connected")
        case .paymentRequired: return snapshot.state.displayName
        case .signedOut:
            return L10n.string(AccountConnectionPresentation.usesProviderLanguage(harness) ? "No saved connection" : "Not signed in")
        case .unavailable: return L10n.string("Runtime unavailable")
        case .actionRequired: return L10n.string("Account needs attention")
        case .unknown:
            if harness == .pi, snapshot.providerID == nil { return L10n.string("Choose provider") }
            return L10n.string("Status not verified")
        }
    }
    var usageUnavailableText: String {
        guard let snapshot else { return L10n.string("Checking account…") }
        if snapshot.state != .signedIn { return status }
        return L10n.string("Quota not reported")
    }
}

enum AccountChoiceProjection {
    static func choices(harnesses: [HarnessKind], connections: [ProviderConnection],
                        defaults: [HarnessKind: HarnessAccountSnapshot], snapshots: [String: HarnessAccountSnapshot],
                        knownAccounts: [String: RememberedAccount] = [:]) -> [AccountChoice] {
        harnesses.flatMap { harness in
            let stored = connections.filter { $0.harness == harness }
            let native = defaults[harness]?.state != .signedOut
                || stored.allSatisfy { snapshots[$0.id].map { $0.state != .signedIn } ?? false }
                ? [AccountChoice(harness: harness, connection: nil, snapshot: defaults[harness],
                                 known: knownAccounts[AccountChoice.nativeID(for: harness)])] : []
            return native + stored.map {
                AccountChoice(harness: harness, connection: $0, snapshot: snapshots[$0.id], known: knownAccounts[$0.id])
            }
        }
    }
}

struct ProviderConnectionDisplay {
    let title: String
    let accessibilityTitle: String

    init(choice: AccountChoice?, automatic: Bool = false) {
        title = automatic ? L10n.string("Automatic") : choice?.composerTitle ?? L10n.string("Account unavailable")
        accessibilityTitle = automatic ? L10n.string("Automatic") : choice?.fullTitle ?? L10n.string("Account unavailable")
    }
}
