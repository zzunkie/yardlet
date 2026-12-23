import Foundation

extension BrowserTaskProfiles.Choice {
    @MainActor
    func title(in profiles: BrowserTaskProfiles) -> String {
        switch self {
        case .shared: L10n.string("Shared")
        case .temporary: L10n.string("Private")
        case .named(let id): profiles.namedProfile(id)?.name ?? L10n.string("Shared")
        }
    }

    @MainActor
    func help(in profiles: BrowserTaskProfiles) -> String {
        switch self {
        case .shared:
            L10n.string("This task uses the shared browser profile, with your sign-ins.")
        case .temporary:
            L10n.string("This task starts with no cookies or site data, and they are gone once its tabs close.")
        case .named(let id):
            L10n.format("This task uses the browser profile “%@”.", profiles.namedProfile(id)?.name ?? "")
        }
    }
}

extension BrowserTaskProfiles {
    func isPillShown(for session: UUID) -> Bool {
        choice(for: session) != .shared || !namedProfiles.isEmpty
    }

    func usage(of profile: NamedProfile) -> String? {
        let count = sessions(using: profile.id).count
        return switch count {
        case 0: nil
        case 1: L10n.string("Used by 1 task")
        default: L10n.format("Used by %lld tasks", Int64(count))
        }
    }
}
