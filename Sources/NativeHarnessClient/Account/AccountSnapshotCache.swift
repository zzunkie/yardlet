import Foundation

struct AccountSnapshotCache {
    struct Entry: Codable, Equatable, Sendable {
        let harness: HarnessKind
        let providerID: String?
        let state: AccountAuthState
        let accountLabel: String?
        let accountOrganization: String?
        let accountPlan: String?
        let loginExpiresAt: Date?
        let checkedAt: Date
        let usage: [AccountUsageMetric]
        let usageResets: AccountUsageResets?
        var lastAccountLabel: String?
        var lastAccountOrganization: String?

        var lastAccount: RememberedAccount? {
            get { RememberedAccount(label: lastAccountLabel, organization: lastAccountOrganization) }
            set {
                lastAccountLabel = newValue?.label
                lastAccountOrganization = newValue?.organization
            }
        }

        var knownAccount: RememberedAccount? {
            state == .signedIn || state == .paymentRequired ? RememberedAccount(label: accountLabel, organization: accountOrganization) : lastAccount
        }

        init?(_ snapshot: HarnessAccountSnapshot) {
            guard [.signedIn, .signedOut, .actionRequired, .paymentRequired].contains(snapshot.state) else { return nil }
            harness = snapshot.harness
            providerID = snapshot.providerID
            state = snapshot.state
            let hasLogin = state == .signedIn || state == .paymentRequired
            accountLabel = hasLogin ? snapshot.accountLabel : nil
            accountOrganization = hasLogin ? snapshot.accountOrganization : nil
            accountPlan = hasLogin ? snapshot.accountPlan : nil
            loginExpiresAt = hasLogin ? snapshot.loginExpiresAt : nil
            lastAccountLabel = nil
            lastAccountOrganization = nil
            checkedAt = snapshot.checkedAt
            usage = hasLogin ? snapshot.usage.filter { $0.evidence != .localSession } : []
            usageResets = hasLogin ? snapshot.usageResets.map { resets in
                AccountUsageResets(availableCount: resets.availableCount,
                    resets: resets.resets.map { AccountUsageResets.Reset(title: $0.title, expiresAt: $0.expiresAt) },
                    purchaseURL: resets.purchaseURL, restores: resets.restores)
            } : nil
        }

        func snapshot(id: String) -> HarnessAccountSnapshot {
            HarnessAccountSnapshot(
                id: id, harness: harness, providerID: providerID, state: state,
                accountLabel: accountLabel, accountOrganization: accountOrganization,
                accountPlan: accountPlan, loginExpiresAt: loginExpiresAt,
                detail: state == .signedIn ? ProviderSignIn.signedInDetail(harness)
                    : state == .paymentRequired ? state.displayName : ProviderSignIn.neededHere(harness),
                credentialOwner: HarnessCatalog.descriptor(for: harness)
                    .map { L10n.format("%@ credential store", $0.displayName) } ?? "",
                checkedAt: checkedAt, usage: usage, usageResets: usageResets, canLogin: false, canLogout: false,
                lastAccount: lastAccount
            )
        }
    }

    private struct File: Codable {
        var version = 1
        var entries: [String: Entry]
    }

    static func defaultKey(for harness: HarnessKind) -> String { "native:\(harness.rawValue)" }

    let fileURL: URL?
    private(set) var entries: [String: Entry] = [:]

    init(fileURL: URL?) {
        self.fileURL = fileURL
        guard let fileURL else { return }
        StateFileWriter.shared.flush()
        guard let data = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let file = try? decoder.decode(File.self, from: data), file.version == 1 else { return }
        entries = file.entries
    }

    mutating func remember(_ snapshot: HarnessAccountSnapshot, key: String) {
        guard var entry = Entry(snapshot) else { return }
        if entry.state != .signedIn && entry.state != .paymentRequired {
            entry.lastAccount = snapshot.lastAccount ?? entries[key]?.knownAccount
            if entry.state == .actionRequired, entry.lastAccount == nil {
                forget(key)
                return
            }
        }
        guard entries[key] != entry else { return }
        entries[key] = entry
        write()
    }

    mutating func forget(_ key: String) {
        guard entries.removeValue(forKey: key) != nil else { return }
        write()
    }

    mutating func retain(keys: Set<String>) {
        let retired = Set(HarnessCatalog.retired.map(Self.defaultKey(for:)))
        let stale = entries.keys.filter { retired.contains($0) || (!keys.contains($0) && !$0.hasPrefix("native:")) }
        guard !stale.isEmpty else { return }
        for key in stale { entries.removeValue(forKey: key) }
        write()
    }

    private func write() {
        guard let fileURL else { return }
        let file = File(entries: entries)
        StateFileWriter.shared.write(fileURL) {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys]
            try StateFile.write(encoder.encode(file), to: fileURL, isPrivate: true)
        }
    }
}

enum AccountReadingStatus: String, Equatable, Sendable {
    case current
    case remembered
    case checkFailed
}

struct AccountFreshness: Equatable, Sendable {
    let checkedAt: Date?
    let status: AccountReadingStatus?
    let isChecking: Bool
}

enum AccountFreshnessProjection {
    static func freshness(
        of choices: [AccountChoice],
        status: (AccountChoice) -> AccountReadingStatus?,
        isChecking: (AccountChoice) -> Bool
    ) -> AccountFreshness {
        let statuses = choices.compactMap(status)
        let combined: AccountReadingStatus? = if statuses.isEmpty { nil }
            else if statuses.contains(.current) { .current }
            else if statuses.contains(.checkFailed) { .checkFailed }
            else { .remembered }
        return AccountFreshness(
            checkedAt: choices.compactMap { $0.snapshot?.checkedAt }.max(),
            status: combined,
            isChecking: choices.contains(where: isChecking)
        )
    }

    static func text(_ freshness: AccountFreshness, now: Date = Date()) -> String? {
        text(checkedAt: freshness.checkedAt, status: freshness.status, isChecking: freshness.isChecking, now: now)
    }

    static func text(checkedAt: Date?, status: AccountReadingStatus?, isChecking: Bool, now: Date = Date()) -> String? {
        guard let checkedAt else { return nil }
        let age = now.timeIntervalSince(checkedAt)
        let relative = age < 60 ? nil : RelativeTime.ago(checkedAt, relativeTo: now)
        if status == .checkFailed, !isChecking {
            return relative.map { L10n.format("Couldn't refresh · updated %@", $0) }
                ?? L10n.string("Couldn't refresh · updated just now")
        }
        return relative.map { L10n.format("Updated %@", $0) } ?? L10n.string("Updated just now")
    }
}
