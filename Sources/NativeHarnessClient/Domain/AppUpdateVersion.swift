import Foundation

enum AppUpdateVersion {
    static func major(of version: String) -> Int? {
        version.wholeMatch(of: /[vV]?([0-9]+)(?:\.[0-9]+){0,3}(?:[-+][0-9A-Za-z.+-]+)?/).flatMap { Int($0.1) }
    }

    static func requiresConfirmation(from current: String, to next: String) -> Bool {
        guard let current = major(of: current), let next = major(of: next) else { return true }
        return current != next
    }

    static func mayInstall(_ next: String, over current: String, confirmed: String?) -> Bool {
        !requiresConfirmation(from: current, to: next) || confirmed == next
    }

    static func displayVersion(of version: String) -> String {
        guard let parts = version.wholeMatch(of: /[vV]?([0-9]+\.[0-9]+)\.0/) else { return version }
        return String(parts.1)
    }
}

struct AppUpdateOffer: Equatable, Sendable {
    let version: String
    let requiresConfirmation: Bool

    init(version: String, over current: String) {
        self.version = version
        requiresConfirmation = AppUpdateVersion.requiresConfirmation(from: current, to: version)
    }

    var confirmedVersion: String? { requiresConfirmation ? version : nil }
}
