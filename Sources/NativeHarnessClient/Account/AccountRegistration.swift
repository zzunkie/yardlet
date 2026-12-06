import Foundation

enum AccountRegistration: Hashable, Sendable {
    case principal(user: String, workspace: String)
    case store(path: String, provider: String?)
    case directories([String])
    case independent
    case unverified

    typealias Loader = @Sendable (HarnessKind, ProviderConnection?, URL?) async -> AccountRegistration

    static func read(harness: HarnessKind, accounts: [ProviderConnection], executable: URL?,
                     loader: Loader?, simulated: Bool, manager: CodexEnvironmentManager?, home: URL,
                     environment: [String: String]) async -> [String: Self] {
        await withTaskGroup(of: (String, Self).self) { group in
            for connection in [nil] + accounts.map(Optional.some) {
                let id = connection?.id ?? AccountChoice.nativeID(for: harness)
                group.addTask {
                    if let loader { return (id, await loader(harness, connection, executable)) }
                    guard harness == .codex || harness == .claudeCode else {
                        return (id, folder(harness: harness, connection: connection, home: home, environment: environment))
                    }
                    if simulated { return (id, .independent) }
                    guard let executable else { return (id, .unverified) }
                    if let path = connection?.homePath {
                        var directory: ObjCBool = false
                        if !FileManager.default.fileExists(atPath: path, isDirectory: &directory) || !directory.boolValue {
                            return (id, .independent)
                        }
                    }
                    let broker = HarnessAccountBroker(codexEnvironmentManager: manager, connection: connection)
                    return (id, await broker.registration(for: harness, executableURL: executable))
                }
            }
            var readings: [String: Self] = [:]
            for await (id, reading) in group { readings[id] = reading }
            return readings
        }
    }

    static func codex(_ response: JSONValue?) -> Self {
        guard let sessions = response?["sessions"]?.arrayValue else { return .unverified }
        let active = sessions.filter { $0["isActive"]?.boolValue == true }
        if active.isEmpty, sessions.isEmpty { return .independent }
        guard active.count == 1, let session = active.first,
              let user = field(session["userId"]), let workspace = field(session["selectedWorkspaceAccountId"])
        else { return .unverified }
        return .principal(user: user, workspace: workspace)
    }

    static func claude(_ response: JSONValue?) -> Self {
        guard let loggedIn = response?["loggedIn"]?.boolValue else { return .unverified }
        guard loggedIn else { return .independent }
        guard let method = field(response?["authMethod"]) else { return .unverified }
        guard method == "claude.ai" else { return .independent }
        guard let email = field(response?["email"]), let organization = field(response?["orgId"]) else { return .unverified }
        return .principal(user: email, workspace: organization)
    }

    private static func field(_ value: JSONValue?) -> String? {
        guard let string = value?.stringValue, !string.isEmpty,
              string == string.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        return string
    }

    static func folder(harness: HarnessKind, connection: ProviderConnection?, home: URL,
                       environment: [String: String]) -> Self {
        if connection == nil, HarnessConnectionCapabilities.capabilities(for: harness).supportsSeparateHome {
            var isolated = environment
            isolated["YARDLET_ACCOUNT_ENVIRONMENT"] = "isolated"
            if RuntimeProcessEnvironment.accountScoped(isolated).count != isolated.count { return .unverified }
        }
        let path: URL
        var provider: String?
        switch harness {
        case .antigravityCLI, .cursorAgent, .museCode, .kiroCLI:
            return .store(path: harness.rawValue, provider: nil)
        case .openCode:
            let routes = [("XDG_CONFIG_HOME", ".config"), ("XDG_DATA_HOME", ".local/share"),
                          ("XDG_STATE_HOME", ".local/state"), ("XDG_CACHE_HOME", ".cache")]
            let settings = connection?.environment ?? environment
            let paths = routes.map { key, fallback in
                let root = settings[key].flatMap { PathRules.current.isAbsolute($0) ? URL(filePath: $0) : nil }
                    ?? home.appending(path: fallback)
                return ProjectSidebarPresentation.folderKey(for: root.resolvingSymlinksInPath())
            }
            return .directories(paths)
        case .pi, .hermes, .kimiCode, .grokBuild:
            if let saved = connection?.homePath {
                path = URL(filePath: saved)
            } else {
                let location: (String, String) = switch harness {
                case .pi: ("PI_CODING_AGENT_DIR", ".pi/agent")
                case .hermes: ("HERMES_HOME", ".hermes")
                case .kimiCode: ("KIMI_CODE_HOME", ".kimi-code")
                default: ("GROK_HOME", ".grok")
                }
                let root = environment[location.0].flatMap { PathRules.current.isAbsolute($0) ? URL(filePath: $0) : nil }
                    ?? home.appending(path: location.1)
                path = root
            }
            if harness == .pi {
                provider = connection?.providerID ?? HarnessAccountBroker.piConfiguredProvider(homePath: path.nativePath)
                guard provider != nil else { return .unverified }
            }
            return .store(path: ProjectSidebarPresentation.folderKey(for: path.resolvingSymlinksInPath()), provider: provider)
        default:
            return .unverified
        }
    }

    static func owners(_ readings: [(String, Self)]) -> [String: String] {
        var first: [Self: String] = [:]
        var duplicates: [String: String] = [:]
        for (id, identity) in readings {
            switch identity {
            case .principal, .store, .directories:
                if let owner = first[identity] { duplicates[id] = owner } else { first[identity] = id }
            case .independent, .unverified: continue
            }
        }
        return duplicates
    }
}
