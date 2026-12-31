import Foundation

struct BotEgressRule: Hashable, Sendable {
    var host: String
    var ports: Set<Int> = [443]
    var reachesLoopback = false

    func matches(_ host: String, port: Int) -> Bool {
        guard ports.contains(port) else { return false }
        if self.host.hasPrefix("*.") {
            let suffix = String(self.host.dropFirst(1))
            return host.hasSuffix(suffix) && host.count > suffix.count
        }
        return host == self.host
    }
}

enum BotEgressDecision: Equatable, Sendable {
    case allow(reachesLoopback: Bool)
    case refuse(String)
}

struct BotEgressPolicy: Equatable, Sendable {
    var rules: [BotEgressRule]

    func decide(host rawHost: String, port: Int) -> BotEgressDecision {
        let host = Self.normalized(rawHost)
        guard !host.isEmpty, (1...65_535).contains(port) else { return .refuse("no host or port") }
        guard !Self.isAddressLiteral(host) else { return .refuse("addresses are not allowed, only host names") }
        guard let rule = rules.first(where: { $0.matches(host, port: port) }) else {
            return .refuse("\(host):\(port) is not on this agent's list")
        }
        return .allow(reachesLoopback: rule.reachesLoopback)
    }

    static func permits(resolved addresses: [[UInt8]], reachesLoopback: Bool) -> Bool {
        !addresses.isEmpty && addresses.allSatisfy { address in
            guard let kind = classify(address) else { return false }
            return kind == .public || (reachesLoopback && kind == .loopback)
        }
    }

    static func normalized(_ host: String) -> String {
        var host = host.trimmingCharacters(in: .whitespaces).lowercased()
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        while host.hasSuffix(".") { host.removeLast() }
        return host
    }

    static func isAddressLiteral(_ host: String) -> Bool {
        if host.contains(":") { return true }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard let last = labels.last, !last.isEmpty else { return false }
        if last.allSatisfy(\.isNumber) { return true }
        return last.hasPrefix("0x") && last.dropFirst(2).allSatisfy(\.isHexDigit)
    }

    enum AddressKind: Equatable, Sendable {
        case `public`
        case loopback
        case `private`
    }

    static func classify(_ address: [UInt8]) -> AddressKind? {
        switch address.count {
        case 4: return classify(v4: address)
        case 16:
            if address[0..<10].allSatisfy({ $0 == 0 }), address[10] == 0xff, address[11] == 0xff {
                return classify(v4: Array(address[12..<16]))
            }
            if address[0..<15].allSatisfy({ $0 == 0 }) { return address[15] == 1 ? .loopback : .private }
            if address[0] & 0xfe == 0xfc { return .private }
            if address[0] == 0xfe, address[1] & 0xc0 == 0x80 { return .private }
            if address[0] == 0xff { return .private }
            if address[0] == 0x00 || address[0] == 0x01 { return .private }
            if address[0] == 0x20, address[1] == 0x02 { return classify(v4: Array(address[2..<6])) }
            if address[0] == 0x00, address[1] == 0x64, address[2] == 0xff, address[3] == 0x9b {
                return classify(v4: Array(address[12..<16]))
            }
            return .public
        default: return nil
        }
    }

    private static func classify(v4 a: [UInt8]) -> AddressKind {
        switch (a[0], a[1]) {
        case (127, _): return .loopback
        case (0, _), (10, _), (169, 254), (192, 168): return .private
        case (172, 16...31), (100, 64...127), (198, 18...19): return .private
        case (224...255, _): return .private
        default: return .public
        }
    }
}
