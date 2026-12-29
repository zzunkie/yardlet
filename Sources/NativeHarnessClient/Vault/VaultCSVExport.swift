import Foundation

enum VaultCSVExport {
    static let header = ["Title", "URL", "Username", "Password", "Notes", "OTPAuth"]

    struct Row: Equatable, Sendable {
        var title: String
        var url: String
        var username: String
        var password: String
        var notes: String
        var otpAuth: String

        var fields: [String] { [title, url, username, password, notes, otpAuth] }
    }

    static func rows(of item: VaultItem, secret: VaultSecret) -> [Row] {
        let password = secret.password ?? ""
        let code = secret.oneTimeCode.map { otpAuth($0, issuer: item.name, account: item.username) } ?? ""
        guard !password.isEmpty || !code.isEmpty else { return [] }
        let fields = (item.fields ?? []) + (secret.fields ?? [])
        let notes = fields.filter { !$0.value.isEmpty }.map { "\($0.title): \($0.value)" }.joined(separator: "\n")
        let sites = secret.savedSites ?? item.sites
        let addresses = sites.isEmpty ? [""] : sites.map(address(of:))
        return addresses.map { Row(title: item.name, url: $0, username: item.username, password: password, notes: notes,
                                   otpAuth: code) }
    }

    static func text(_ rows: [Row]) -> String {
        ([header] + rows.map(\.fields)).map { $0.map(field).joined(separator: ",") }.joined(separator: "\r\n") + "\r\n"
    }

    static func address(of site: String) -> String {
        (site.contains("://") ? site : "https://" + site) + "/"
    }

    static func otpAuth(_ secret: OneTimeCodeSecret, issuer: String, account: String) -> String {
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        func encoded(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? "" }
        let label = account.isEmpty ? encoded(issuer) : "\(encoded(issuer)):\(encoded(account))"
        return "otpauth://totp/\(label)?secret=\(Base32.encode(secret.key))&issuer=\(encoded(issuer))"
            + "&algorithm=\(secret.algorithm.rawValue.uppercased())&digits=\(secret.digits)&period=\(secret.period)"
    }

    private static func field(_ value: String) -> String {
        let scalars = value.unicodeScalars
        let needsQuotes = scalars.contains { $0 == "," || $0 == "\"" || CharacterSet.newlines.contains($0) }
            || [scalars.first, scalars.last].contains { $0.map(CharacterSet.whitespacesAndNewlines.contains) == true }
        guard needsQuotes else { return value }
        var quoted = String.UnicodeScalarView()
        quoted.append("\"")
        for scalar in scalars {
            quoted.append(scalar)
            if scalar == "\"" { quoted.append("\"") }
        }
        quoted.append("\"")
        return String(quoted)
    }
}

extension VaultCenter {
    struct SignInExport: Equatable {
        var count: Int
        var unreadable: Int
    }

    func exportSignIns(isConfirmed: Bool = false, choosingFile chooseFile: @MainActor () async -> URL?) async throws -> SignInExport? {
        guard isAllowedBuild else { return nil }
        if !isConfirmed, await !confirmPerson(L10n.string("export all saved passwords to a file")) { return nil }
        guard let file = await chooseFile() else { return nil }
        var rows: [VaultCSVExport.Row] = []
        var count = 0
        var unreadable = 0
        await beginChange()
        do {
            defer { endChange() }
            for item in items {
                guard let secret = await secret(of: item.id) else {
                    if item.hasPassword || item.hasOneTimeCode { unreadable += 1 }
                    continue
                }
                let itemRows = VaultCSVExport.rows(of: item, secret: secret)
                guard !itemRows.isEmpty else { continue }
                rows += itemRows
                count += 1
            }
        }
        try writeFile(Data(VaultCSVExport.text(rows).utf8), to: file)
        return SignInExport(count: count, unreadable: unreadable)
    }
}
