import Foundation

enum HarnessAdapterRoute: Sendable {
    case legacy
    case yardletProtocol
}

struct HarnessRoutingPolicy: Sendable {
    let codex: HarnessAdapterRoute
    let structuredHeadless: HarnessAdapterRoute
    let msp: HarnessAdapterRoute
    let acp: HarnessAdapterRoute
    let piRPC: HarnessAdapterRoute
    let claude: HarnessAdapterRoute

    static let productDefault = HarnessRoutingPolicy(
        codex: .yardletProtocol,
        structuredHeadless: .yardletProtocol,
        msp: .yardletProtocol,
        acp: .yardletProtocol,
        piRPC: .yardletProtocol,
        claude: .yardletProtocol
    )
    static let legacy = HarnessRoutingPolicy(
        codex: .legacy,
        structuredHeadless: .legacy,
        msp: .legacy,
        acp: .legacy,
        piRPC: .legacy,
        claude: .legacy
    )

    func route(for harness: HarnessKind) -> HarnessAdapterRoute {
        if harness == .codex {
            return codex
        }
        if harness == .cursorAgent {
            return structuredHeadless
        }
        if harness == .claudeCode {
            return claude
        }
        if HarnessCatalog.descriptor(for: harness)?.transport == .msp {
            return msp
        }
        if HarnessCatalog.descriptor(for: harness)?.transport == .acp {
            return acp
        }
        if HarnessCatalog.descriptor(for: harness)?.transport == .piRPC {
            return piRPC
        }
        return .legacy
    }
}

actor HarnessRegistry {
    struct Key: Hashable, Sendable {
        let harness: HarnessKind
        let executableURL: URL
        let environmentScope: SessionEnvironmentScope
        let connection: ProviderConnection?

        init(harness: HarnessKind, executableURL: URL, environmentScope: SessionEnvironmentScope = .native,
             connection: ProviderConnection? = nil) {
            self.harness = harness
            self.executableURL = executableURL.standardizedFileURL
            self.environmentScope = environmentScope
            self.connection = connection
        }
    }

    typealias Factory = @Sendable (HarnessKind, URL) -> any HarnessAdapter

    private let factory: Factory?
    private let codexEnvironmentManager: CodexEnvironmentManager?
    private let routingPolicy: HarnessRoutingPolicy
    private let runtimeOverrides: CLIRuntimeOverrides?
    private let versions: RuntimeVersionCache?
    private let antigravitySchemaCopies: AntigravitySchemaCopies?
    private var adapters: [Key: any HarnessAdapter] = [:]
    nonisolated let startsHarnessesInTaskFolders: Bool

    init(
        factory: Factory? = nil,
        codexEnvironmentManager: CodexEnvironmentManager? = nil,
        routingPolicy: HarnessRoutingPolicy = .productDefault,
        runtimeOverrides: CLIRuntimeOverrides? = nil,
        versions: RuntimeVersionCache? = nil,
        antigravitySchemaCopies: AntigravitySchemaCopies? = nil,
        startsHarnessesInTaskFolders: Bool? = nil
    ) {
        self.factory = factory
        self.startsHarnessesInTaskFolders = startsHarnessesInTaskFolders ?? (factory == nil)
        self.codexEnvironmentManager = codexEnvironmentManager
        self.routingPolicy = routingPolicy
        self.runtimeOverrides = runtimeOverrides
        self.versions = versions
        self.antigravitySchemaCopies = antigravitySchemaCopies
    }

    func adapter(
        for harness: HarnessKind,
        executableURL: URL,
        environmentScope: SessionEnvironmentScope = .native,
        connection: ProviderConnection? = nil
    ) async -> any HarnessAdapter {
        await adapter(for: Key(harness: harness, executableURL: executableURL, environmentScope: environmentScope,
                               connection: connection))
    }

    func adapter(for key: Key) async -> any HarnessAdapter {
        if let adapter = adapters[key] {
            return adapter
        }
        let harness = key.harness
        let started = startedExecutable(for: harness, requested: key.executableURL)
        if factory == nil, harness == .antigravityCLI, let version = await versions?.version(of: started),
           AntigravityTransport.isTooOld(version) {
            return UnsupportedHarnessAdapter(kind: harness, executableURL: started,
                                             reason: AntigravityTransport.updateMessage(version: version))
        }
        if let adapter = adapters[key] {
            return adapter
        }
        let adapter = factory?(harness, started)
            ?? makeDefaultAdapter(
                harness: harness,
                executableURL: started,
                environmentScope: key.environmentScope,
                connection: key.connection
            )
        adapters[key] = adapter
        return adapter
    }

    func startedExecutable(for harness: HarnessKind, requested: URL) -> URL {
        runtimeOverrides?.executable(for: harness, requested: requested.standardizedFileURL) ?? requested.standardizedFileURL
    }

    func runningCodexModels(for key: Key) async throws -> [CodexModelOption]? {
        let adapter = adapters[key]
        let codex = adapter as? CodexAdapter ?? (adapter as? YHPCodexCompatibilityAdapter)?.codexAdapter
        return try await codex?.modelsIfRunning()
    }

    func invalidateAll() {
        adapters.removeAll()
    }

    func invalidate(harness: HarnessKind) {
        adapters = adapters.filter { $0.key.harness != harness }
    }

    func invalidate(_ key: Key) {
        adapters.removeValue(forKey: key)
    }

    func invalidate(_ adapter: any HarnessAdapter) {
        let identity = ObjectIdentifier(adapter as AnyObject)
        adapters = adapters.filter { ObjectIdentifier($0.value as AnyObject) != identity }
    }

    private func makeDefaultAdapter(
        harness: HarnessKind,
        executableURL: URL,
        environmentScope: SessionEnvironmentScope,
        connection: ProviderConnection?
    ) -> any HarnessAdapter {
        if harness == .codex {
            let environmentManager = connection?.codexEnvironmentManager() ?? codexEnvironmentManager
                ?? CodexEnvironmentManager(paths: .live())
            let legacy = CodexAdapter(
                executableURL: executableURL,
                environmentManager: environmentManager,
                environmentScope: environmentScope,
                namesNewThreads: true,
                predictsNextMessages: true,
                saysSkippedHooks: true,
                resourceOwner: .codexAppServer(CodexAppServerIdentity(connection: connection,
                                                                      environmentScope: environmentScope)),
                visualizationFolders: CodexVisualizationFolders(paths: environmentManager.paths, scope: environmentScope)
            )
            switch routingPolicy.route(for: harness) {
            case .legacy:
                return legacy
            case .yardletProtocol:
                return YHPCodexCompatibilityAdapter(
                    adapter: legacy,
                    manifest: HarnessProtocolCompatibilityManifest.codex()
                )
            }
        }
        if harness == .claudeCode {
            let legacy = ClaudeAdapter(executableURL: executableURL, environmentOverrides: connection?.environment ?? [:])
            switch routingPolicy.route(for: harness) {
            case .legacy:
                return legacy
            case .yardletProtocol:
                return YHPProviderCompatibilityAdapter(
                    adapter: legacy,
                    manifest: HarnessProtocolCompatibilityManifest.claude()
                )
            }
        }
        if HarnessCatalog.descriptor(for: harness)?.transport == .msp {
            let legacy = MuseAdapter(
                kind: harness,
                executableURL: executableURL,
                launchArguments: HarnessCatalog.descriptor(for: harness)?.launchArguments
                    ?? ["serve"]
            )
            switch routingPolicy.route(for: harness) {
            case .legacy:
                return legacy
            case .yardletProtocol:
                return YHPProviderCompatibilityAdapter(
                    adapter: legacy,
                    manifest: HarnessProtocolCompatibilityManifest.msp(harness)
                )
            }
        }
        if HarnessCatalog.descriptor(for: harness)?.transport == .acp {
            let legacy = ACPAdapter(kind: harness, executableURL: executableURL,
                launchArguments: ACPLaunchConfiguration.arguments(for: harness, connection: connection),
                launchEnvironmentOverrides: connection?.environment,
                schemaCopies: harness == .antigravityCLI ? antigravitySchemaCopies?.counting(executableURL) : nil,
                conversationStore: harness == .antigravityCLI ? .live : nil,
                liveSteer: harness == .antigravityCLI ? .live : nil)
            switch routingPolicy.route(for: harness) {
            case .legacy:
                return legacy
            case .yardletProtocol:
                return YHPProviderCompatibilityAdapter(
                    adapter: legacy,
                    manifest: HarnessProtocolCompatibilityManifest.acp(harness)
                )
            }
        }
        if HarnessCatalog.descriptor(for: harness)?.transport == .piRPC {
            let legacy = PiRPCAdapter(kind: harness, executableURL: executableURL,
                launchArguments: (HarnessCatalog.descriptor(for: harness)?.launchArguments ?? []) + (connection?.launchArguments ?? []),
                environmentOverrides: connection?.environment ?? [:])
            switch routingPolicy.route(for: harness) {
            case .legacy:
                return legacy
            case .yardletProtocol:
                return YHPProviderCompatibilityAdapter(
                    adapter: legacy,
                    manifest: HarnessProtocolCompatibilityManifest.piRPC(harness)
                )
            }
        }
        if harness == .cursorAgent {
            let legacy = StructuredHeadlessAdapter(kind: harness, executableURL: executableURL)
            switch routingPolicy.route(for: harness) {
            case .legacy:
                return legacy
            case .yardletProtocol:
                return YHPProviderCompatibilityAdapter(
                    adapter: legacy,
                    manifest: HarnessProtocolCompatibilityManifest.structuredHeadless(harness),
                    interruptEventPolicy: .synthesizeCanceled,
                    canceledTurnProjection: .omit
                )
            }
        }
        return UnsupportedHarnessAdapter(kind: harness, executableURL: executableURL)
    }
}
