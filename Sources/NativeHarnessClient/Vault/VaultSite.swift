import Foundation

struct PublicSuffixList: Sendable {
    private let rules: Set<String>
    private let wildcards: Set<String>
    private let exceptions: Set<String>

    init(text: String) {
        var rules = Set<String>()
        var wildcards = Set<String>()
        var exceptions = Set<String>()
        for line in text.split(whereSeparator: \.isNewline) {
            let rule = line.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
            guard !rule.isEmpty, !rule.hasPrefix("//") else { continue }
            let lowered = rule.lowercased()
            if lowered.hasPrefix("!") {
                exceptions.insert(String(lowered.dropFirst()))
            } else if lowered.hasPrefix("*.") {
                wildcards.insert(String(lowered.dropFirst(2)))
            } else {
                rules.insert(lowered)
            }
        }
        self.rules = rules
        self.wildcards = wildcards
        self.exceptions = exceptions
    }

    static let bundled: PublicSuffixList = {
        let packaged = Bundle.main.bundleURL.pathExtension == "app"
        let url = Bundle.main.url(forResource: "public_suffix_list", withExtension: "dat")
            ?? (packaged ? nil : Bundle.module.url(forResource: "public_suffix_list", withExtension: "dat"))
        let text = url.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        return PublicSuffixList(text: text)
    }()

    private func suffixLength(of labels: [String]) -> Int {
        var longest = 1
        for index in labels.indices {
            let candidate = labels[index...].joined(separator: ".")
            if exceptions.contains(candidate) { return labels.count - index - 1 }
            if rules.contains(candidate) { longest = max(longest, labels.count - index) }
            if index + 1 < labels.count, wildcards.contains(labels[(index + 1)...].joined(separator: ".")) {
                longest = max(longest, labels.count - index)
            }
        }
        return longest
    }

    func registrableDomain(of host: String) -> String? {
        let labels = host.lowercased().split(separator: ".").map(String.init)
        guard !labels.isEmpty, !labels.contains(where: \.isEmpty) else { return nil }
        guard !rules.isEmpty || !wildcards.isEmpty else { return labels.count > 1 ? labels.joined(separator: ".") : nil }
        let length = suffixLength(of: labels)
        guard labels.count > length else { return nil }
        return labels.suffix(length + 1).joined(separator: ".")
    }

    func isPublicSuffix(_ host: String) -> Bool {
        let labels = host.lowercased().split(separator: ".").map(String.init)
        return !labels.isEmpty && suffixLength(of: labels) >= labels.count
    }
}

enum VaultSite {
    private static let localHosts: Set<String> = ["localhost", "127.0.0.1", "[::1]", "::1"]

    static func origin(of address: String) -> String? {
        guard let url = URL(string: address), let scheme = url.scheme?.lowercased(),
              let host = url.host(percentEncoded: false)?.lowercased(), !host.isEmpty else { return nil }
        let port = url.port.map { ":\($0)" } ?? ""
        let name = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        return "\(scheme)://\(name)\(port)"
    }

    private static let untrustedMark = "untrusted-"

    static func needsCertificate(_ origin: String) -> Bool {
        guard let url = URL(string: origin), url.scheme?.lowercased() == "https" else { return false }
        return !localHosts.contains(url.host(percentEncoded: false)?.lowercased() ?? "")
    }

    static func untrusted(_ origin: String) -> String {
        needsCertificate(origin) ? untrustedMark + origin : origin
    }

    static func isUntrusted(_ origin: String) -> Bool { origin.hasPrefix(untrustedMark) }

    static func normalize(_ text: String, suffixes: PublicSuffixList = .bundled) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return nil }
        if trimmed.contains("://") {
            guard let origin = origin(of: trimmed), let url = URL(string: origin),
                  let host = url.host(percentEncoded: false) else { return nil }
            switch url.scheme {
            case "http":
                return localHosts.contains(host) ? origin : nil
            case "https":
                return localHosts.contains(host) ? origin : normalize(host, suffixes: suffixes)
            default:
                return nil
            }
        }
        let host = trimmed.split(separator: "/").first.map(String.init) ?? trimmed
        let bare = host.split(separator: ":").first.map(String.init) ?? host
        guard !bare.isEmpty, !bare.hasPrefix("."), !bare.hasSuffix("."), bare.contains(".") || localHosts.contains(bare),
              !suffixes.isPublicSuffix(bare) else { return nil }
        return bare
    }

    static func suggestion(for address: String, suffixes: PublicSuffixList = .bundled) -> String? {
        guard let origin = origin(of: address), let url = URL(string: origin),
              let host = url.host(percentEncoded: false) else { return nil }
        if localHosts.contains(host) { return origin }
        guard url.scheme == "https" else { return nil }
        if isAddress(host) { return host }
        return suffixes.registrableDomain(of: host) ?? normalize(host, suffixes: suffixes)
    }

    static func isAddress(_ host: String) -> Bool {
        host.contains(":") || (!host.isEmpty && host.allSatisfy { $0.isASCII && ($0.isNumber || $0 == ".") })
    }

    static func matches(_ site: String, origin pageOrigin: String) -> Bool {
        guard let page = origin(of: pageOrigin), let url = URL(string: page),
              let host = url.host(percentEncoded: false) else { return false }
        if site.contains("://") { return origin(of: site) == page }
        guard url.scheme == "https", !isAddress(host) && !isAddress(site) || host == site else { return false }
        return host == site || host.hasSuffix("." + site)
    }

    static func matches(_ sites: [String], origins: [String]) -> Bool {
        !origins.isEmpty && origins.allSatisfy { origin in sites.contains { matches($0, origin: origin) } }
    }

    static func isNamed(_ site: String, by name: String, suffixes: PublicSuffixList = .bundled) -> Bool {
        guard !site.contains("://"), !isAddress(site),
              let label = (suffixes.registrableDomain(of: site) ?? site).split(separator: ".").first else { return false }
        let own = label.lowercased().filter { $0.isLetter || $0.isNumber }
        let words = name.lowercased().split { !$0.isLetter && !$0.isNumber }
        return !own.isEmpty && (words.first.map(String.init) == own || words.joined() == own)
    }

    static func host(of address: String) -> String {
        URL(string: address)?.host(percentEncoded: false) ?? address
    }
}
