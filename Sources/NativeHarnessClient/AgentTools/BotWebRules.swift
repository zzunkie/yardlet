import Foundation
import YardletRemote

enum BotWebRules {
    private static let localSuffixes = [".localhost", ".local", ".internal", ".lan", ".home.arpa", ".intranet", ".corp"]

    static func mayOpen(_ target: BrowserNavigationTarget) -> Bool {
        switch target {
        case .blank: true
        case let .site(site): !isLocal(site.host) && !site.namesThisMac
        case .file, .other: false
        }
    }

    static func isLocal(_ host: String) -> Bool {
        let host = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
        if !host.contains(".") && !host.contains(":") { return true }
        if localSuffixes.contains(where: host.hasSuffix) { return true }
        if let bytes = RemoteAddressSelection.numbers(of: host) {
            if bytes.count == 4 {
                return bytes[0] == 0 || bytes[0] == 10 || bytes[0] == 127 || bytes[0] == 169 && bytes[1] == 254
                    || bytes[0] == 172 && bytes[1] & 0xF0 == 16 || bytes[0] == 192 && bytes[1] == 168
                    || bytes[0] == 100 && bytes[1] & 0xC0 == 64
            }
            let mapped = bytes.prefix(12).elementsEqual([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xFF, 0xFF])
            return bytes.allSatisfy { $0 == 0 } || bytes.prefix(15).allSatisfy { $0 == 0 } && bytes[15] == 1
                || bytes[0] & 0xFE == 0xFC || bytes[0] == 0xFE && bytes[1] & 0xC0 == 0x80
                || mapped && isLocal(bytes.suffix(4).map(String.init).joined(separator: "."))
        }
        return false
    }
}
