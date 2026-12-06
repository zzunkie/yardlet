import Foundation

struct HarnessAccountPlugin: Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    let marketplace: String?
    let description: String?
    let isEnabled: Bool
}

protocol HarnessAccountPluginSwitching: Actor {
    nonisolated var switchesAccountPlugins: Bool { get }
    func accountPlugins() async throws -> [HarnessAccountPlugin]
    func setAccountPlugin(_ id: String, enabled: Bool) async throws
}

protocol HarnessSkillSwitching: Actor {
    func setSkill(at path: String, enabled: Bool) async throws
}

enum HarnessSwitchReach: Equatable, Sendable {
    case account
    case sharedSettings

    static func of(folder: URL, among folders: [URL], fileName: String) -> HarnessSwitchReach {
        let own = folder.standardizedFileURL
        let file = own.appending(path: fileName).resolvingSymlinksInPath()
        let shared = folders.map(\.standardizedFileURL).contains { other in
            other != own && other.appending(path: fileName).resolvingSymlinksInPath() == file
        }
        return shared ? .sharedSettings : .account
    }
}

struct HarnessSwitchState: Equatable, Sendable {
    var accountPlugins: [HarnessAccountPlugin]?
    var reach = HarnessSwitchReach.account
    var errors: [String] = []
    var isLoading = false
}
