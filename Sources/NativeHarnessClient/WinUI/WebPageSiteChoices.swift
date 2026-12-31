import Foundation

@MainActor
final class WebPageSiteChoices {
    private struct Choices: Codable, Equatable {
        var popups: Set<String> = []
        var apps: [String: Set<String>] = [:]
        var permissions: [String: [String: Bool]] = [:]

        init() {}

        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            popups = try values.decodeIfPresent(Set<String>.self, forKey: .popups) ?? []
            apps = try values.decodeIfPresent([String: Set<String>].self, forKey: .apps) ?? [:]
            permissions = try values.decodeIfPresent([String: [String: Bool]].self, forKey: .permissions) ?? [:]
        }

        func joined(with earlier: Choices) -> Choices {
            var all = self
            all.popups.formUnion(earlier.popups)
            all.apps.merge(earlier.apps) { $0.union($1) }
            all.permissions.merge(earlier.permissions) { current, old in current.merging(old) { kept, _ in kept } }
            return all
        }
    }

    private let file: URL
    private var saved: [String: Choices] = [:]
    private var temporary: [String: Choices] = [:]
    private var isUnread = false

    init(file: URL) {
        self.file = file
        takeSaved()
        guard isUnread else { return }
        Task { [weak self] in
            while self?.isUnread == true {
                await StateFile.waitUntilReadable(file)
                self?.save()
            }
        }
    }

    private func takeSaved() {
        StateFileWriter.shared.flush()
        do {
            let read = try StateFile.readOrSetAside(file) { try JSONDecoder().decode([String: Choices].self, from: $0) } ?? [:]
            isUnread = false
            saved.merge(read) { current, earlier in current.joined(with: earlier) }
        } catch {
            isUnread = true
        }
    }

    static func origin(of address: String) -> String? {
        guard let url = URL(string: address), let scheme = url.scheme?.lowercased(), let host = url.host()?.lowercased(),
              !host.isEmpty else { return nil }
        let usual = scheme == "https" ? 443 : scheme == "http" ? 80 : nil
        return "\(scheme)://\(host)" + (url.port.flatMap { $0 == usual ? nil : ":\($0)" } ?? "")
    }

    func allowsPopups(from address: String, profile: BrowserTabProfile?) -> Bool {
        guard let origin = Self.origin(of: address) else { return false }
        return choices(of: profile).popups.contains(origin)
    }

    func setPopups(allowed: Bool, from address: String, profile: BrowserTabProfile?) {
        guard let origin = Self.origin(of: address) else { return }
        change(profile) { choices in
            if allowed { choices.popups.insert(origin) } else { choices.popups.remove(origin) }
        }
    }

    func opensApp(for address: String, from origin: String, profile: BrowserTabProfile?) -> Bool {
        guard let origin = Self.origin(of: origin), let scheme = BrowserURLPolicy.scheme(of: address) else { return false }
        return choices(of: profile).apps[origin]?.contains(scheme) ?? false
    }

    func allowApp(scheme: String, from origin: String, profile: BrowserTabProfile?) {
        guard let origin = Self.origin(of: origin) else { return }
        change(profile) { $0.apps[origin, default: []].insert(scheme.lowercased()) }
    }

    func permission(_ name: String, of address: String, profile: BrowserTabProfile?) -> Bool? {
        guard let origin = Self.origin(of: address) else { return nil }
        return choices(of: profile).permissions[origin]?[name]
    }

    func setPermission(_ name: String, allowed: Bool, of address: String, profile: BrowserTabProfile?) {
        guard let origin = Self.origin(of: address) else { return }
        change(profile) { $0.permissions[origin, default: [:]][name] = allowed }
    }

    func keepsAnswers(of address: String, profile: BrowserTabProfile?) -> Bool {
        guard let origin = Self.origin(of: address) else { return false }
        let kept = choices(of: profile)
        return kept.permissions[origin] != nil || kept.apps[origin] != nil
    }

    func forgetAnswers(of address: String, profile: BrowserTabProfile?) {
        guard let origin = Self.origin(of: address) else { return }
        change(profile) { choices in
            choices.permissions[origin] = nil
            choices.apps[origin] = nil
        }
    }

    func forget(profile: String) {
        temporary[profile] = nil
        guard saved.removeValue(forKey: profile) != nil else { return }
        save()
    }

    private func choices(of profile: BrowserTabProfile?) -> Choices {
        let name = WebPageRules.profileName(of: profile)
        return (profile?.kind == .ephemeral ? temporary[name] : saved[name]) ?? Choices()
    }

    private func change(_ profile: BrowserTabProfile?, _ edit: (inout Choices) -> Void) {
        let name = WebPageRules.profileName(of: profile), before = choices(of: profile)
        var next = before
        edit(&next)
        guard next != before else { return }
        if profile?.kind == .ephemeral {
            temporary[name] = next
        } else {
            saved[name] = next
            save()
        }
    }

    private func save() {
        if isUnread, !StateFile.isHeld(file) { takeSaved() }
        guard !isUnread else { return }
        let saved = saved, file = file
        StateFileWriter.shared.write(file) { try StateFile.write(JSONEncoder().encode(saved), to: file) }
    }
}
