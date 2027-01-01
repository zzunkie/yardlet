import Foundation

protocol HarnessAdapter: Actor {
    nonisolated var kind: HarnessKind { get }

    func probeRuntime() async throws -> HarnessRuntimeDescriptor
    func createSession(_ request: CreateHarnessSessionRequest) async throws -> HarnessSessionHandle
    func resumeSession(providerSessionID: String, localSessionID: UUID, workspaceURL: URL) async throws -> HarnessSessionHandle
    func send(_ prompt: String, to session: HarnessSessionHandle) async throws
    func send(_ input: HarnessUserInput, to session: HarnessSessionHandle) async throws
    func interrupt(_ session: HarnessSessionHandle) async throws
    func respond(
        to permissionRequestID: String,
        decision: PermissionDecision,
        in session: HarnessSessionHandle
    ) async throws
    func events(for session: HarnessSessionHandle) async -> AsyncStream<HarnessEventEnvelope>
    func close(_ session: HarnessSessionHandle) async
}

extension HarnessAdapter {
    func send(_ input: HarnessUserInput, to session: HarnessSessionHandle) async throws {
        guard input.images.isEmpty else {
            throw HarnessAdapterError.capabilityUnavailable(
                L10n.format("%@ cannot send image attachments", kind.displayName)
            )
        }
        try await send(input.promptText, to: session)
    }
}

protocol HarnessWorkspaceRootsConfiguring: Actor {
    func setAdditionalWorkspaceRoots(_ roots: [URL], for localSessionID: UUID) async
}

protocol HarnessInstructionSourceReporting: Actor {
    func instructionSources(for localSessionID: UUID) async -> [String]?
}

protocol HarnessImageInputReporting: Actor {
    func acceptsImageInput(for localSessionID: UUID) async -> Bool?
    func acceptsAudioInput(for localSessionID: UUID) async -> Bool?
}

protocol HarnessModelCatalogReporting: Actor {
    func advertisedModels(for localSessionID: UUID) async -> [HarnessModelOption]?
}

protocol HarnessLaunchOptionConfiguring: Actor {
    func setLaunchOptions(_ options: [String: String], for localSessionID: UUID) async
}

protocol HarnessCleanLaunchConfiguring: Actor {
    func prepareCleanLaunch(for localSessionID: UUID) async -> Bool
}

protocol HarnessReleasedSessionReopening: Actor {
    nonisolated var reopensReleasedSessions: Bool { get }
}

protocol HarnessSharedProcessRecycling: Actor {
    func sharedLaneStatuses(idleSince: [UUID: Date],
                            busySessions: Set<UUID>,
                            sessionsWithActiveAgentRuns: Set<UUID>) async -> [HarnessMemorySaver.SharedACPLaneStatus]
}

protocol HarnessTaskSightReceiving: Actor {
    func setUnseen(since: Date?, for localSessionID: UUID) async
}

protocol HarnessHistoryFreeSessionConfiguring: Actor {
    func keepNoHistory(for localSessionID: UUID) async -> Bool
}

protocol HarnessIdleCompacting: Actor {
    func promptCache(for localSessionID: UUID) async -> ClaudePromptCacheState?
    func idleCompactionFacts(for localSessionID: UUID) async -> IdleCompactionFacts
}

protocol HarnessPermissionActionResponding: Actor {
    func respond(
        to permissionRequestID: String,
        selectedActionID: String,
        in session: HarnessSessionHandle
    ) async throws
}

protocol HarnessStructuredPermissionResponding: Actor {
    func respond(
        to permissionRequestID: String,
        answer: PermissionStructuredAnswer,
        in session: HarnessSessionHandle
    ) async throws
}

protocol HarnessSessionLifecycleProviding: Actor {
    func archiveProviderSession(providerSessionID: String) async throws
    func unarchiveProviderSession(providerSessionID: String) async throws
    func deleteProviderSession(_ session: HarnessSessionHandle) async throws
    func renameProviderSession(_ session: HarnessSessionHandle, to title: String) async throws
}

protocol HarnessRunningSessionRenaming: Actor {
    func renameRunningSession(_ session: HarnessSessionHandle, to title: String) async throws
}

protocol HarnessTaskTitleSuggesting: Actor {
    func suggestTaskTitle(fromRecentConversation excerpt: String) async throws -> String
}

struct HarnessRequestAlreadyAnswered: Error {}

enum HarnessAdapterError: Error, Equatable, Sendable {
    case runtimeNotFound(URL?)
    case unsupportedRuntime(version: String)
    case capabilityUnavailable(String)
    case invalidProviderEvent(String)
    case requestRefused(String)
    case processExited(code: Int32, message: String)
    case attachmentUnreadable(URL)
}

extension HarnessAdapterError {
    static func ending(code: Int32, printed: String) -> HarnessAdapterError? {
        code == 0 && !PrintedReason.isNamed(in: printed) ? nil : .processExited(code: code, message: printed)
    }

    static func notRunning(_ code: Int32?, printed: String, _ words: String) -> HarnessAdapterError {
        let code = code ?? -1
        return .processExited(code: code, message: printed.isEmpty && ProgramCrash.words(code) == nil ? words : printed)
    }

    static func isPlain(_ code: Int32) -> Bool { code >= -1 && code < 0x4000_0000 }

    static func shown(_ code: Int32) -> String {
        isPlain(code) ? String(code) : "0x" + String(UInt32(bitPattern: code), radix: 16, uppercase: true)
    }

    static func exitWords(_ code: Int64) -> String {
        let short = Int32(truncatingIfNeeded: code)
        return isPlain(short) ? L10n.format("Exit code %lld", code) : L10n.format("Exit code %@", shown(short))
    }
}

extension HarnessAdapterError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case let .runtimeNotFound(url):
            guard let url else {
                return L10n.string("This harness's program wasn't found. Install it, or choose it in Settings › Harnesses.")
            }
            return L10n.format("“%@” wasn't found. Install it again, or choose another program in Settings › Harnesses.",
                               url.programPath)
        case let .unsupportedRuntime(version):
            return L10n.format(
                "Yardlet doesn't work with this version: %@. Look for an update in Settings › CLI Updates, or update Yardlet.",
                version
            )
        case let .capabilityUnavailable(message), let .invalidProviderEvent(message), let .requestRefused(message):
            return message
        case let .processExited(code, message):
            guard let detail = PrintedReason.words(in: message) ?? ProgramCrash.words(code) else {
                return L10n.format("Harness process exited (%@)", Self.shown(code))
            }
            return L10n.format("Harness process exited (%@): %@", Self.shown(code), detail)
        case let .attachmentUnreadable(url):
            return L10n.format(
                "Attachment could not be read: %@",
                url.programPath
            )
        }
    }
}
