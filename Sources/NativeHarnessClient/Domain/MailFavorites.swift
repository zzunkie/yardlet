import Foundation

struct MailFavorite: Codable, Hashable, Sendable, Identifiable {
    enum Kind: String, Codable, Hashable, Sendable {
        case folder
        case person
    }

    var kind: Kind
    var name: String
    var accountID: UUID? = nil
    var folderID: String? = nil
    var address: String? = nil

    static func folder(_ folderID: String, of accountID: UUID, named name: String) -> MailFavorite {
        MailFavorite(kind: .folder, name: name, accountID: accountID, folderID: folderID)
    }

    static func person(_ address: String, named name: String? = nil) -> MailFavorite {
        MailFavorite(kind: .person, name: name ?? address, address: address)
    }

    var id: String {
        switch kind {
        case .folder: "folder:\(accountID?.uuidString ?? ""):\(folderID ?? "")"
        case .person: "person:\((address ?? "").lowercased())"
        }
    }

    var selection: MailboxSelection? {
        guard kind == .folder, let accountID, let folderID else { return nil }
        return .folder(accountID: accountID, folderID: folderID)
    }

    var checked: MailFavorite? {
        var kept = self
        kept.name = Self.shown(name)
        switch kind {
        case .folder:
            guard accountID != nil, let folderID, !folderID.isEmpty, folderID.utf8.count <= 1_024,
                  !folderID.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
            kept.address = nil
        case .person:
            guard let address = Self.address(address ?? "") else { return nil }
            kept.address = address
            kept.accountID = nil
            kept.folderID = nil
            if kept.name.isEmpty { kept.name = address }
        }
        return kept
    }

    static let longestName = 200

    static func shown(_ name: String) -> String {
        let plain = String(String.UnicodeScalarView(name.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }))
        var kept = String(plain.trimmingCharacters(in: .whitespacesAndNewlines).prefix(longestName))
        while kept.utf8.count > longestName * 4 { kept.removeLast() }
        return kept
    }

    static func address(_ text: String) -> String? {
        let address = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard address.utf8.count <= 254, let at = address.lastIndex(of: "@") else { return nil }
        let local = address[..<at], domain = address[address.index(after: at)...]
        let refused = CharacterSet.whitespacesAndNewlines.union(.controlCharacters).union(CharacterSet(charactersIn: "<>()[],;:\\\""))
        guard !local.isEmpty, local.utf8.count <= 64, !domain.isEmpty, !local.contains("@"),
              !address.unicodeScalars.contains(where: refused.contains),
              domain.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({ !$0.isEmpty && $0.utf8.count <= 63 }),
              !local.hasPrefix("."), !local.hasSuffix("."), !local.contains("..") else { return nil }
        return address
    }
}

enum MailFavorites {
    static let limit = 50

    static func checked(_ list: [MailFavorite], accounts: Set<UUID>? = nil, keeping most: Int = limit) -> [MailFavorite] {
        var seen: Set<String> = []
        return Array(list.compactMap(\.checked).filter { favorite in
            if let accounts, let account = favorite.accountID, !accounts.contains(account) { return false }
            return seen.insert(favorite.id).inserted
        }.prefix(most))
    }
}

struct MailFavoritesStore {
    static let key = "Yardlet.mailFavorites"
    let defaults: UserDefaults?

    func load() -> [MailFavorite] {
        guard let data = defaults?.data(forKey: Self.key),
              let list = try? JSONDecoder().decode([Lossy].self, from: data) else { return [] }
        return MailFavorites.checked(list.compactMap(\.favorite))
    }

    @discardableResult
    func saving(_ list: [MailFavorite]) -> [MailFavorite] {
        let kept = MailFavorites.checked(list)
        guard let defaults else { return kept }
        if kept.isEmpty {
            defaults.removeObject(forKey: Self.key)
        } else if let data = try? JSONEncoder().encode(kept) {
            defaults.set(data, forKey: Self.key)
        }
        return kept
    }

    struct Lossy: Decodable {
        var favorite: MailFavorite?

        init(from decoder: any Decoder) throws {
            favorite = try? MailFavorite(from: decoder)
        }
    }
}
