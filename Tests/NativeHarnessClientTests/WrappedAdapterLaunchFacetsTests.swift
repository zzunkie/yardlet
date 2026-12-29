import Foundation
import XCTest
@testable import NativeHarnessClient

final class WrappedAdapterLaunchFacetsTests: XCTestCase {
    func testBothWrappersHandTheLaunchSettingsToTheWrappedAdapter() async throws {
        let claude = LaunchRecordingAdapter(kind: .claudeCode)
        let codex = LaunchRecordingAdapter(kind: .codex)
        let wrappers: [(LaunchRecordingAdapter, any HarnessAdapter)] = [
            (claude, YHPProviderCompatibilityAdapter(adapter: claude, manifest: HarnessProtocolCompatibilityManifest.claude())),
            (codex, YHPCodexCompatibilityAdapter(adapter: codex, manifest: HarnessProtocolCompatibilityManifest.codex()))
        ]
        let server = AgentToolServerLaunch(command: "/tmp/yardlet-mcp", environment: ["YARDLET_TASK": "fixture"])
        for (wrapped, wrapper) in wrappers {
            let id = UUID()
            try await XCTUnwrap(wrapper as? any HarnessLaunchOptionConfiguring).setLaunchOptions(["model": "fixture"], for: id)
            try await XCTUnwrap(wrapper as? any HarnessWorkspaceRootsConfiguring)
                .setAdditionalWorkspaceRoots([URL(filePath: "/tmp/extra")], for: id)
            try await XCTUnwrap(wrapper as? any HarnessAgentToolConfiguring).setAgentToolServer(server, for: id)
            let sources = try await XCTUnwrap(wrapper as? any HarnessInstructionSourceReporting).instructionSources(for: id)
            XCTAssertEqual(sources, ["/tmp/AGENTS.md"], "\(wrapped.kind)")
            let options = await wrapped.launchOptions[id]
            let roots = await wrapped.roots[id]
            let servers = await wrapped.servers[id]
            XCTAssertEqual(options, ["model": "fixture"], "\(wrapped.kind)")
            XCTAssertEqual(roots, [URL(filePath: "/tmp/extra")], "\(wrapped.kind)")
            XCTAssertEqual(servers, .some(server), "\(wrapped.kind)")
        }
    }

    func testBothWrappersKeepABotInsideItsLimitsOrTheBotDoesNotStart() async throws {
        let fence = HarnessBotSessionPolicy(turnsOffMemory: true, turnsOffConnectors: true, blocksShellAndWeb: true)
        let claude = LaunchRecordingAdapter(kind: .claudeCode)
        let codex = LaunchRecordingAdapter(kind: .codex)
        let wrappers: [(LaunchRecordingAdapter, any HarnessAdapter)] = [
            (claude, YHPProviderCompatibilityAdapter(adapter: claude, manifest: HarnessProtocolCompatibilityManifest.claude())),
            (codex, YHPCodexCompatibilityAdapter(adapter: codex, manifest: HarnessProtocolCompatibilityManifest.codex()))
        ]
        for (wrapped, wrapper) in wrappers {
            let id = UUID()
            let fenced = try await XCTUnwrap(wrapper as? any HarnessBotSessionConfiguring).setBotSessionPolicy(fence, for: id)
            XCTAssertTrue(fenced, "\(wrapped.kind)")
            let policies = await wrapped.policies[id]
            XCTAssertEqual(policies, fence, "\(wrapped.kind)")
        }
        let unfenced = await WrappedAdapterLaunchFacets(wrapping: BareAdapter()).setBotSessionPolicy(fence, for: UUID())
        XCTAssertFalse(unfenced)

        let runner = HarnessBotRunner(adapterSource: { _, _ in BareAdapter() })
        let launch = BotRunnerLaunch(botID: "bot", workingFolder: FileManager.default.temporaryDirectory,
                                     harnessID: HarnessKind.claudeCode.rawValue, accountID: nil, instructions: nil, policy: fence)
        do {
            _ = try await runner.start(launch)
            XCTFail("a bot started without its limits")
        } catch {
            XCTAssertTrue(error is BotRunnerError, "\(error)")
        }
    }

    func testAFacetTheWrappedAdapterLacksIsSkipped() async {
        let facets = WrappedAdapterLaunchFacets(wrapping: BareAdapter())
        let id = UUID()
        await facets.setLaunchOptions(["model": "fixture"], for: id)
        await facets.setAdditionalWorkspaceRoots([URL(filePath: "/tmp/extra")], for: id)
        await facets.setAgentToolServer(nil, for: id)
        let sources = await facets.instructionSources(for: id)
        XCTAssertNil(sources)
    }
}

private actor LaunchRecordingAdapter: HarnessAdapter, HarnessLaunchOptionConfiguring, HarnessWorkspaceRootsConfiguring,
    HarnessInstructionSourceReporting, HarnessAgentToolConfiguring, HarnessBotSessionConfiguring {
    nonisolated let kind: HarnessKind
    private(set) var policies: [UUID: HarnessBotSessionPolicy] = [:]
    private(set) var launchOptions: [UUID: [String: String]] = [:]
    private(set) var roots: [UUID: [URL]] = [:]
    private(set) var servers: [UUID: AgentToolServerLaunch?] = [:]

    init(kind: HarnessKind) { self.kind = kind }

    func setLaunchOptions(_ options: [String: String], for localSessionID: UUID) { launchOptions[localSessionID] = options }
    func setAdditionalWorkspaceRoots(_ roots: [URL], for localSessionID: UUID) { self.roots[localSessionID] = roots }
    func setAgentToolServer(_ server: AgentToolServerLaunch?, for localSessionID: UUID) { servers[localSessionID] = .some(server) }
    func instructionSources(for localSessionID: UUID) -> [String]? { ["/tmp/AGENTS.md"] }
    func setBotSessionPolicy(_ policy: HarnessBotSessionPolicy, for localSessionID: UUID) -> Bool {
        policies[localSessionID] = policy
        return true
    }

    func probeRuntime() async throws -> HarnessRuntimeDescriptor { throw HarnessAdapterError.capabilityUnavailable("fixture") }
    func createSession(_ request: CreateHarnessSessionRequest) async throws -> HarnessSessionHandle {
        throw HarnessAdapterError.capabilityUnavailable("fixture")
    }
    func resumeSession(providerSessionID: String, localSessionID: UUID, workspaceURL: URL) async throws -> HarnessSessionHandle {
        throw HarnessAdapterError.capabilityUnavailable("fixture")
    }
    func send(_ prompt: String, to session: HarnessSessionHandle) async throws {}
    func interrupt(_ session: HarnessSessionHandle) async throws {}
    func respond(to permissionRequestID: String, decision: PermissionDecision, in session: HarnessSessionHandle) async throws {}
    func events(for session: HarnessSessionHandle) async -> AsyncStream<HarnessEventEnvelope> { AsyncStream { $0.finish() } }
    func close(_ session: HarnessSessionHandle) async {}
}

private actor BareAdapter: HarnessAdapter {
    nonisolated let kind = HarnessKind.claudeCode
    func probeRuntime() async throws -> HarnessRuntimeDescriptor { throw HarnessAdapterError.capabilityUnavailable("fixture") }
    func createSession(_ request: CreateHarnessSessionRequest) async throws -> HarnessSessionHandle {
        throw HarnessAdapterError.capabilityUnavailable("fixture")
    }
    func resumeSession(providerSessionID: String, localSessionID: UUID, workspaceURL: URL) async throws -> HarnessSessionHandle {
        throw HarnessAdapterError.capabilityUnavailable("fixture")
    }
    func send(_ prompt: String, to session: HarnessSessionHandle) async throws {}
    func interrupt(_ session: HarnessSessionHandle) async throws {}
    func respond(to permissionRequestID: String, decision: PermissionDecision, in session: HarnessSessionHandle) async throws {}
    func events(for session: HarnessSessionHandle) async -> AsyncStream<HarnessEventEnvelope> { AsyncStream { $0.finish() } }
    func close(_ session: HarnessSessionHandle) async {}
}
