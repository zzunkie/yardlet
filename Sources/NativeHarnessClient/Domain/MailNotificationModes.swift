import Foundation

enum MailNotificationMode: String, CaseIterable, Sendable {
    case off
    case favorites
    case all

    var title: String {
        switch self {
        case .off: L10n.string("Off")
        case .favorites: L10n.string("Favorite people only")
        case .all: L10n.string("All mail")
        }
    }
}

enum NotificationRouting {
    static var summary: String {
        L10n.string("Notifications ring on the computer you're using. When you're not using a computer, they go to your phone.")
    }
}

struct MailNotificationAccount: Identifiable, Hashable {
    let id: UUID
    let address: String
}

struct MailNotificationModes {
    static let key = "Yardlet.mailNotificationModes"
    static let carriedKey = "Yardlet.mailNotificationCarried"
    static let perAccount = "per_account"
    private static let done = "done"
    private static let pendingAll = "pendingAll"

    var defaults: UserDefaults

    init(defaults: UserDefaults = .yardlet) {
        self.defaults = defaults
    }

    private var pendingMode: MailNotificationMode? {
        let raw = defaults.string(forKey: Self.carriedKey)
        if raw == Self.pendingAll { return .all }
        return raw.flatMap(MailNotificationMode.init(rawValue:))
    }

    var fallbackMode: MailNotificationMode {
        pendingMode ?? .off
    }

    private var stored: [String: String] {
        defaults.dictionary(forKey: Self.key) as? [String: String] ?? [:]
    }

    func mode(for account: UUID) -> MailNotificationMode {
        if let saved = stored[account.uuidString].flatMap(MailNotificationMode.init(rawValue:)) { return saved }
        return pendingMode ?? .off
    }

    func set(_ mode: MailNotificationMode, for account: UUID) {
        var modes = stored
        modes[account.uuidString] = mode.rawValue
        defaults.set(modes, forKey: Self.key)
    }

    func setAll(_ mode: MailNotificationMode, for accounts: [UUID] = []) {
        if accounts.isEmpty {
            defaults.set(mode.rawValue, forKey: Self.carriedKey)
            defaults.removeObject(forKey: Self.key)
            return
        }
        var modes = stored
        for account in accounts { modes[account.uuidString] = mode.rawValue }
        defaults.set(modes, forKey: Self.key)
        defaults.set(Self.done, forKey: Self.carriedKey)
    }

    func sharedMode(for accounts: [UUID] = []) -> MailNotificationMode? {
        guard !accounts.isEmpty else {
            let saved = Set(stored.values.compactMap(MailNotificationMode.init(rawValue:)))
            if saved.isEmpty { return fallbackMode }
            return saved.count == 1 ? saved.first : nil
        }
        let resolved = Set(accounts.map(mode(for:)))
        return resolved.count == 1 ? resolved.first : nil
    }

    func keep(_ accounts: Set<UUID>) {
        let kept = stored.filter { key, _ in UUID(uuidString: key).map(accounts.contains) ?? false }
        if kept.count != stored.count { defaults.set(kept, forKey: Self.key) }
    }

    static func carryOver(in defaults: UserDefaults, accounts: Set<UUID>? = nil) {
        if defaults.object(forKey: carriedKey) == nil {
            let earlier = defaults.object(forKey: MailboxPreference.notificationsKey) as? Bool
            let usedMail = MailboxPreference.isOn(in: defaults) || defaults.object(forKey: MailboxPreference.cursorsKey) != nil
            let carryAll = earlier ?? usedMail
            defaults.removeObject(forKey: MailboxPreference.notificationsKey)
            defaults.set(carryAll ? pendingAll : done, forKey: carriedKey)
        }
        guard let accounts, let raw = defaults.string(forKey: carriedKey) else { return }
        if raw == pendingAll {
            var modes = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
            for account in accounts where modes[account.uuidString] == nil {
                modes[account.uuidString] = MailNotificationMode.all.rawValue
            }
            if !modes.isEmpty { defaults.set(modes, forKey: key) }
            defaults.set(done, forKey: carriedKey)
            return
        }
        guard !accounts.isEmpty, let prechosen = MailNotificationMode(rawValue: raw) else { return }
        var modes = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        for account in accounts where modes[account.uuidString] == nil {
            modes[account.uuidString] = prechosen.rawValue
        }
        defaults.set(modes, forKey: key)
        defaults.set(done, forKey: carriedKey)
    }

    static func rings(_ thread: MailThreadSummary, mode: MailNotificationMode, me: String?, favorites: [MailFavorite]) -> Bool {
        switch mode {
        case .off: return false
        case .all: return true
        case .favorites:
            let people = Set(favorites.filter { $0.kind == .person }.compactMap { $0.address?.lowercased() })
            let own = me?.lowercased()
            guard let latest = thread.senders.first(where: { $0.address.lowercased() != own }) else { return false }
            return people.contains(latest.address.lowercased())
        }
    }
}
