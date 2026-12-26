#if DEBUG
import Foundation

struct WindowsVaultQAItems: Decodable {
    struct Entry: Decodable {
        var name: String
        var sites: [String]
        var username: String?
        var password: String?
        var setupKey: String?
        var policy: VaultItem.Policy?
    }

    static let variable = "YARDLET_VAULT_QA_ITEMS"
    var items: [Entry]

    init(file: URL) throws {
        self = try JSONDecoder().decode(Self.self, from: Data(contentsOf: file))
    }

    @MainActor
    func save(in center: VaultCenter) async -> Int {
        var saved = 0
        for entry in items {
            let item = VaultItem(name: entry.name, sites: entry.sites, username: entry.username ?? "",
                                 policy: entry.policy ?? .always)
            let code = entry.setupKey.flatMap(OneTimeCodeSecret.init(setupText:))
            let secret = VaultSecret(password: entry.password, oneTimeCode: code)
            if (try? await center.save(item, secret: secret)) != nil { saved += 1 }
        }
        return saved
    }
}
#endif
