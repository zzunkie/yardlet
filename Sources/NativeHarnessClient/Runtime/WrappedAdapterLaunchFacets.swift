import Foundation

struct WrappedAdapterLaunchFacets: Sendable {
    private let launchOptions: (any HarnessLaunchOptionConfiguring)?
    private let workspaceRoots: (any HarnessWorkspaceRootsConfiguring)?
    private let instructionSources: (any HarnessInstructionSourceReporting)?
    private let agentTools: (any HarnessAgentToolConfiguring)?
    private let yardletInstructions: (any HarnessYardletInstructionsConfiguring)?
    private let cleanLaunch: (any HarnessCleanLaunchConfiguring)?
    private let history: (any HarnessHistoryFreeSessionConfiguring)?
    private let sight: (any HarnessTaskSightReceiving)?
    private let bot: (any HarnessBotSessionConfiguring)?

    init(wrapping adapter: any HarnessAdapter) {
        launchOptions = adapter as? any HarnessLaunchOptionConfiguring
        workspaceRoots = adapter as? any HarnessWorkspaceRootsConfiguring
        instructionSources = adapter as? any HarnessInstructionSourceReporting
        agentTools = adapter as? any HarnessAgentToolConfiguring
        yardletInstructions = adapter as? any HarnessYardletInstructionsConfiguring
        cleanLaunch = adapter as? any HarnessCleanLaunchConfiguring
        history = adapter as? any HarnessHistoryFreeSessionConfiguring
        sight = adapter as? any HarnessTaskSightReceiving
        bot = adapter as? any HarnessBotSessionConfiguring
    }

    func setBotSessionPolicy(_ policy: HarnessBotSessionPolicy, for localSessionID: UUID) async -> Bool {
        await bot?.setBotSessionPolicy(policy, for: localSessionID) ?? false
    }

    func setUnseen(since date: Date?, for localSessionID: UUID) async {
        await sight?.setUnseen(since: date, for: localSessionID)
    }

    func prepareCleanLaunch(for localSessionID: UUID) async -> Bool {
        await cleanLaunch?.prepareCleanLaunch(for: localSessionID) ?? false
    }

    func keepNoHistory(for localSessionID: UUID) async -> Bool {
        await history?.keepNoHistory(for: localSessionID) ?? false
    }

    func setLaunchOptions(_ options: [String: String], for localSessionID: UUID) async {
        await launchOptions?.setLaunchOptions(options, for: localSessionID)
    }

    func setAdditionalWorkspaceRoots(_ roots: [URL], for localSessionID: UUID) async {
        await workspaceRoots?.setAdditionalWorkspaceRoots(roots, for: localSessionID)
    }

    func instructionSources(for localSessionID: UUID) async -> [String]? {
        await instructionSources?.instructionSources(for: localSessionID) ?? nil
    }

    func setAgentToolServer(_ server: AgentToolServerLaunch?, for localSessionID: UUID) async {
        await agentTools?.setAgentToolServer(server, for: localSessionID)
    }

    func setYardletInstructions(_ instructions: YardletInstructionsDelivery?, for localSessionID: UUID) async {
        await yardletInstructions?.setYardletInstructions(instructions, for: localSessionID)
    }
}

protocol WrappedAdapterLaunchForwarding:
    HarnessLaunchOptionConfiguring,
    HarnessWorkspaceRootsConfiguring,
    HarnessInstructionSourceReporting,
    HarnessAgentToolConfiguring,
    HarnessYardletInstructionsConfiguring,
    HarnessCleanLaunchConfiguring,
    HarnessHistoryFreeSessionConfiguring,
    HarnessTaskSightReceiving,
    HarnessBotSessionConfiguring
{
    nonisolated var launchFacets: WrappedAdapterLaunchFacets { get }
}

extension WrappedAdapterLaunchForwarding {
    func prepareCleanLaunch(for localSessionID: UUID) async -> Bool {
        await launchFacets.prepareCleanLaunch(for: localSessionID)
    }

    func setLaunchOptions(_ options: [String: String], for localSessionID: UUID) async {
        await launchFacets.setLaunchOptions(options, for: localSessionID)
    }

    func setAdditionalWorkspaceRoots(_ roots: [URL], for localSessionID: UUID) async {
        await launchFacets.setAdditionalWorkspaceRoots(roots, for: localSessionID)
    }

    func instructionSources(for localSessionID: UUID) async -> [String]? {
        await launchFacets.instructionSources(for: localSessionID)
    }

    func setAgentToolServer(_ server: AgentToolServerLaunch?, for localSessionID: UUID) async {
        await launchFacets.setAgentToolServer(server, for: localSessionID)
    }

    func setYardletInstructions(_ instructions: YardletInstructionsDelivery?, for localSessionID: UUID) async {
        await launchFacets.setYardletInstructions(instructions, for: localSessionID)
    }

    func keepNoHistory(for localSessionID: UUID) async -> Bool {
        await launchFacets.keepNoHistory(for: localSessionID)
    }

    func setUnseen(since date: Date?, for localSessionID: UUID) async {
        await launchFacets.setUnseen(since: date, for: localSessionID)
    }

    func setBotSessionPolicy(_ policy: HarnessBotSessionPolicy, for localSessionID: UUID) async -> Bool {
        await launchFacets.setBotSessionPolicy(policy, for: localSessionID)
    }
}
