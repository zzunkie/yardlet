import Foundation

enum VaultCSVImport {
    struct Entry: Equatable, Sendable {
        var name: String
        var sites: [String]
        var username: String
        var password: String
        var oneTimeCode: OneTimeCodeSecret? = nil
    }

    private static let nameColumns = ["name", "title"]
    private static let addressColumns = ["url", "login_uri"]
    private static let usernameColumns = ["username", "login_username"]
    private static let passwordColumns = ["password", "login_password"]
    private static let codeColumns = ["otpauth", "login_totp", "totp"]

    static func entries(_ text: String, suffixes: PublicSuffixList = .bundled) -> [Entry] {
        let rows = records(text)
        guard let header = rows.first else { return [] }
        let columns = header.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        func column(_ names: [String]) -> Int? {
            names.lazy.compactMap { columns.firstIndex(of: $0) }.first
        }
        guard let address = column(addressColumns), let password = column(passwordColumns) else { return [] }
        let name = column(nameColumns), username = column(usernameColumns), code = column(codeColumns)
        var entries: [Entry] = []
        for row in rows.dropFirst() {
            func value(_ index: Int?) -> String {
                guard let index, row.indices.contains(index) else { return "" }
                return row[index]
            }
            var secret = value(password)
            let oneTimeCode = OneTimeCodeSecret(setupText: value(code))
            let sites = Self.sites(in: value(address), suffixes: suffixes)
            if sites.isEmpty { secret = "" }
            guard !secret.isEmpty || oneTimeCode != nil else { continue }
            let title = value(name).trimmingCharacters(in: .whitespacesAndNewlines)
            let username = value(username).trimmingCharacters(in: .whitespacesAndNewlines)
            let entry = Entry(name: title.isEmpty ? sites.first ?? username : title, sites: sites, username: username,
                              password: secret, oneTimeCode: oneTimeCode)
            if let last = entries.indices.last, !sites.isEmpty, !entries[last].sites.isEmpty,
               entries[last].name == entry.name, entries[last].username == entry.username,
               entries[last].password == entry.password, entries[last].oneTimeCode == entry.oneTimeCode {
                entries[last].sites += sites.filter { !entries[last].sites.contains($0) }
            } else {
                entries.append(entry)
            }
        }
        return entries
    }

    private static func sites(in field: String, suffixes: PublicSuffixList) -> [String] {
        var sites: [String] = []
        for part in field.split(whereSeparator: { $0 == "," || $0.isNewline }) {
            let address = part.trimmingCharacters(in: .whitespaces)
            guard !address.isEmpty else { continue }
            let site = VaultSite.suggestion(for: address, suffixes: suffixes)
                ?? (address.contains("://") ? nil : VaultSite.suggestion(for: "https://" + address, suffixes: suffixes))
            if let site, !sites.contains(site) { sites.append(site) }
        }
        return sites
    }

    static func records(_ text: String) -> [[String]] {
        var records: [[String]] = []
        var record: [String] = []
        var field = String.UnicodeScalarView()
        var quoted = false
        var fieldWasQuoted = false
        var scalars = Array(text.unicodeScalars)
        if scalars.first == "\u{FEFF}" { scalars.removeFirst() }
        var index = 0
        func endField() {
            record.append(String(field))
            field = String.UnicodeScalarView()
            fieldWasQuoted = false
        }
        func endRecord() {
            let wasQuoted = fieldWasQuoted
            endField()
            if !(record.count == 1 && record[0].isEmpty && !wasQuoted) { records.append(record) }
            record = []
        }
        while index < scalars.count {
            let scalar = scalars[index]
            index += 1
            if quoted {
                if scalar == "\"" {
                    if index < scalars.count, scalars[index] == "\"" {
                        field.append("\"")
                        index += 1
                    } else {
                        quoted = false
                    }
                } else {
                    field.append(scalar)
                }
                continue
            }
            switch scalar {
            case "\"" where field.isEmpty && !fieldWasQuoted:
                quoted = true
                fieldWasQuoted = true
            case ",":
                endField()
            case "\r":
                if index < scalars.count, scalars[index] == "\n" { index += 1 }
                endRecord()
            case "\n":
                endRecord()
            default:
                field.append(scalar)
            }
        }
        if !field.isEmpty || !record.isEmpty || fieldWasQuoted { endRecord() }
        return records
    }
}

extension VaultCenter {
    @discardableResult
    func importSignIns(_ entries: [VaultCSVImport.Entry]) async -> Int {
        await beginChange()
        defer { endChange() }
        var saved = 0
        for entry in entries {
            if entry.sites.isEmpty, let code = entry.oneTimeCode, await hasStoredCode(code) { continue }
            if let existing = items.first(where: { item in
                item.username == entry.username && item.sites.contains { entry.sites.contains($0) }
            }) {
                guard var secret = try? await trustedSecret(of: existing) else { continue }
                if !entry.password.isEmpty { secret.password = entry.password }
                if let code = entry.oneTimeCode { secret.oneTimeCode = code }
                guard (try? await saveItem(existing, secret: secret)) != nil else { continue }
            } else {
                var name = entry.name.isEmpty ? L10n.string("Two-factor code") : entry.name
                if !entry.username.isEmpty,
                   items.contains(where: { $0.name.compare(name, options: .caseInsensitive) == .orderedSame }) {
                    name += " (\(entry.username))"
                }
                let item = VaultItem(name: name, sites: entry.sites, username: entry.username, policy: .always)
                let secret = VaultSecret(password: entry.password.isEmpty ? nil : entry.password, oneTimeCode: entry.oneTimeCode)
                guard (try? await saveItem(item, secret: secret)) != nil else { continue }
            }
            saved += 1
        }
        if saved > 0 { _ = await linkSavedCodes() }
        return saved
    }
}
