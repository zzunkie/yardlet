import Foundation

enum VaultCSVImport {
    struct Entry: Equatable, Sendable {
        var name: String
        var sites: [String]
        var username: String
        var password: String
        var oneTimeCode: OneTimeCodeSecret? = nil
    }

    struct LeftOut: Equatable, Sendable {
        enum Reason: Sendable {
            case insecure, noAddress, code, notSaved
        }

        var name: String
        var username: String
        var reason: Reason
    }

    struct Table: Equatable, Sendable {
        var entries: [Entry] = []
        var leftOut: [LeftOut] = []
        var hasColumns = true
        var hasNotes = false
    }

    private struct Place {
        var site: String
        var host: String
    }

    private static let nameColumns = ["name", "title", "account"]
    private static let addressColumns = ["url", "login_uri", "web site"]
    private static let usernameColumns = ["username", "login_username", "login name"]
    private static let mailColumns = ["email"]
    private static let passwordColumns = ["password", "login_password"]
    private static let codeColumns = ["otpauth", "login_totp", "totp", "otpurl", "otpsecret"]
    private static let noteColumns = ["note", "notes", "comments", "extra"]

    static func entries(_ text: String, suffixes: PublicSuffixList = .bundled) -> [Entry] {
        table(text, suffixes: suffixes).entries
    }

    static func table(_ text: String, suffixes: PublicSuffixList = .bundled) -> Table {
        let (separator, text) = separated(text)
        let rows = records(text, separator: separator)
        guard let header = rows.first else { return Table(hasColumns: false) }
        let columns = header.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        func column(_ names: [String]) -> Int? {
            names.lazy.compactMap { columns.firstIndex(of: $0) }.first
        }
        guard let address = column(addressColumns), let password = column(passwordColumns) else {
            return Table(hasColumns: false)
        }
        let name = column(nameColumns), username = column(usernameColumns), mail = column(mailColumns)
        let code = column(codeColumns), note = column(noteColumns)
        var table = Table(), entries: [Entry] = [], hosts: [[String]] = []
        for row in rows.dropFirst() {
            func value(_ index: Int?) -> String {
                guard let index, row.indices.contains(index) else { return "" }
                return row[index]
            }
            func holdsText(_ index: Int?) -> Bool { !value(index).allSatisfy(\.isWhitespace) }
            var secret = value(password)
            let oneTimeCode = OneTimeCodeSecret(setupText: value(code))
            let places = Self.places(in: value(address), suffixes: suffixes), sites = places.map(\.site)
            let title = value(name).trimmingCharacters(in: .whitespacesAndNewlines)
            let username = [value(username), value(mail)].lazy
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty } ?? ""
            if sites.isEmpty, !secret.isEmpty {
                let reason: LeftOut.Reason = holdsInsecureAddress(value(address)) ? .insecure : .noAddress
                table.leftOut.append(leftOut(title, at: value(address), username: username, reason: reason))
                secret = ""
            }
            if oneTimeCode == nil, holdsText(code) {
                table.leftOut.append(leftOut(title, at: value(address), username: username, reason: .code))
            }
            if holdsText(note) { table.hasNotes = true }
            guard !secret.isEmpty || oneTimeCode != nil else { continue }
            let entry = Entry(name: title.isEmpty ? sites.first ?? username : title, sites: sites, username: username,
                              password: secret, oneTimeCode: oneTimeCode)
            if let last = entries.indices.last, !sites.isEmpty, !entries[last].sites.isEmpty,
               entries[last].name == entry.name, entries[last].username == entry.username,
               entries[last].password == entry.password, entries[last].oneTimeCode == entry.oneTimeCode {
                entries[last].sites += sites.filter { !entries[last].sites.contains($0) }
                hosts[last] += places.map(\.host).filter { !hosts[last].contains($0) }
            } else {
                entries.append(entry)
                hosts.append(places.map(\.host))
            }
        }
        table.entries = keptApart(entries, hosts: hosts)
        return table
    }

    private static func keptApart(_ entries: [Entry], hosts: [[String]]) -> [Entry] {
        var accounts: [[String]: [Int]] = [:]
        for index in entries.indices where !entries[index].password.isEmpty {
            for site in entries[index].sites { accounts[[site, entries[index].username], default: []].append(index) }
        }
        var entries = entries
        for same in accounts.values where Set(same.map { entries[$0].password }).count > 1
            && Set(same.flatMap { hosts[$0].map(withoutWWW) }).count > 1 {
            for index in same { entries[index].sites = hosts[index] }
        }
        return entries
    }

    private static func withoutWWW(_ host: String) -> String {
        host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    private static func leftOut(_ title: String, at field: String, username: String, reason: LeftOut.Reason) -> LeftOut {
        let address = addresses(in: field).first { ["http", "https"].contains(URL(string: $0)?.scheme?.lowercased()) }
        return LeftOut(name: title.isEmpty ? address.map(VaultSite.host) ?? "" : title, username: username, reason: reason)
    }

    private static func holdsInsecureAddress(_ field: String) -> Bool {
        addresses(in: field).contains { $0.lowercased().hasPrefix("http://") }
    }

    private static func addresses(in field: String) -> [String] {
        field.split(whereSeparator: { $0 == "," || $0.isNewline })
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private static func places(in field: String, suffixes: PublicSuffixList) -> [Place] {
        var places: [Place] = []
        for address in addresses(in: field) {
            let whole = address.contains("://") ? address : "https://" + address
            guard let site = VaultSite.suggestion(for: address, suffixes: suffixes)
                ?? VaultSite.suggestion(for: whole, suffixes: suffixes) else { continue }
            let host = site.contains("://") ? site : VaultSite.normalize(whole, suffixes: suffixes) ?? site
            if !places.contains(where: { $0.site == site && $0.host == host }) { places.append(Place(site: site, host: host)) }
        }
        return places
    }

    private static func separated(_ text: String) -> (separator: Unicode.Scalar, text: String) {
        let text = text.drop { $0 == "\u{FEFF}" || $0.isNewline }
        let first = text.prefix { !$0.isNewline }
        if first.unicodeScalars.count == 5, first.lowercased().hasPrefix("sep="), let named = first.unicodeScalars.last {
            return (named, String(text[first.endIndex...]))
        }
        return (separator(of: text), String(text))
    }

    private static func separator(of text: Substring) -> Unicode.Scalar {
        var isQuoted = false, others: [Unicode.Scalar] = []
        for scalar in text.unicodeScalars {
            if scalar == "\"" { isQuoted.toggle() }
            guard !isQuoted else { continue }
            if scalar == "," { return "," }
            if scalar == "\n" || scalar == "\r" { break }
            if scalar == ";" || scalar == "\t" { others.append(scalar) }
        }
        return others.first ?? ","
    }

    static func records(_ text: String, separator: Unicode.Scalar = ",") -> [[String]] {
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
            case separator:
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
    struct SignInImport: Equatable, Sendable {
        var saved = 0
        var replaced = 0
        var failed: [VaultCSVImport.LeftOut] = []
    }

    @discardableResult
    func importSignIns(_ entries: [VaultCSVImport.Entry]) async -> Int {
        await saveSignIns(entries).saved
    }

    func saveSignIns(_ entries: [VaultCSVImport.Entry]) async -> SignInImport {
        await beginChange()
        defer { endChange() }
        var result = SignInImport(), replaced = Set<UUID>()
        for entry in entries {
            func fail() {
                result.failed.append(.init(name: entry.name, username: entry.username, reason: .notSaved))
            }
            if entry.sites.isEmpty, let code = entry.oneTimeCode, await hasStoredCode(code) { continue }
            if let existing = items.first(where: { item in
                item.username == entry.username && item.sites.contains { entry.sites.contains($0) }
            }) {
                guard var secret = try? await trustedSecret(of: existing) else {
                    fail()
                    continue
                }
                let earlier = secret.password ?? ""
                if !entry.password.isEmpty { secret.password = entry.password }
                if let code = entry.oneTimeCode { secret.oneTimeCode = code }
                guard (try? await saveItem(existing, secret: secret)) != nil else {
                    fail()
                    continue
                }
                if !earlier.isEmpty, earlier != secret.password { replaced.insert(existing.id) }
            } else {
                var name = entry.name.isEmpty ? L10n.string("Two-factor code") : entry.name
                if !entry.username.isEmpty,
                   items.contains(where: { $0.name.compare(name, options: .caseInsensitive) == .orderedSame }) {
                    name += " (\(entry.username))"
                }
                let item = VaultItem(name: name, sites: entry.sites, username: entry.username, policy: .always)
                let secret = VaultSecret(password: entry.password.isEmpty ? nil : entry.password, oneTimeCode: entry.oneTimeCode)
                guard (try? await saveItem(item, secret: secret)) != nil else {
                    fail()
                    continue
                }
            }
            result.saved += 1
        }
        result.replaced = replaced.count
        if result.saved > 0 { _ = await linkSavedCodes() }
        return result
    }
}
