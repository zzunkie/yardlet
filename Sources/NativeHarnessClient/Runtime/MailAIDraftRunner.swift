import Foundation

protocol MailAIDrafting: Sendable {
    func draft(_ context: MailAIDraftContext, harnessID: String) async throws -> String
}

enum MailAIDraftError: Error, Equatable, LocalizedError, Sendable {
    case unknownHarness(String)
    case fencingUnavailable(String)
    case emptyDraft
    case failed(String)

    var errorDescription: String? {
        switch self {
        case let .unknownHarness(name):
            L10n.format("%@ is not available for drafting.", name)
        case let .fencingUnavailable(name):
            L10n.format("%@ cannot run without tools on this computer.", name)
        case .emptyDraft:
            L10n.string("The agent returned an empty draft.")
        case let .failed(message):
            message
        }
    }
}

final class HarnessMailAIDrafter: MailAIDrafting, @unchecked Sendable {
    typealias AdapterSource = @Sendable (_ harness: HarnessKind) async throws -> any HarnessAdapter
    typealias Preflight = @Sendable (_ harness: HarnessKind) async throws -> Void

    private let adapterSource: AdapterSource
    private let preflight: Preflight?
    private let scratchRoot: URL
    private let turnTimeout: Duration

    init(adapterSource: @escaping AdapterSource, preflight: Preflight? = nil, scratchRoot: URL,
         turnTimeout: Duration = .seconds(120)) {
        self.adapterSource = adapterSource
        self.preflight = preflight
        self.scratchRoot = scratchRoot
        self.turnTimeout = turnTimeout
    }

    func draft(_ context: MailAIDraftContext, harnessID: String) async throws -> String {
        let kind = HarnessKind(rawValue: harnessID)
        guard let descriptor = HarnessCatalog.descriptor(for: kind) else {
            throw MailAIDraftError.unknownHarness(harnessID)
        }
        try await preflight?(kind)
        try Task.checkCancellation()

        let folder = scratchRoot.appending(path: "mail-draft-\(UUID().uuidString.lowercased())",
                                           directoryHint: .isDirectory)
        let workspace = folder.appending(path: "workspace", directoryHint: .isDirectory)
        let home = folder.appending(path: "home", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }

        let adapter = try await adapterSource(kind)
        let localID = UUID()
        let tag = MailAIDraftPrompt.makeBoundaryTag()
        let system = MailAIDraftPrompt.systemInstructions(tag: tag)
        let prompt = MailAIDraftPrompt.userPrompt(for: context, tag: tag)

        var policy = HarnessBotSessionPolicy.toolFree
        policy.home = home
        let fenced = await (adapter as? any HarnessBotSessionConfiguring)?.setBotSessionPolicy(policy, for: localID)
        guard fenced == true else {
            throw MailAIDraftError.fencingUnavailable(descriptor.displayName)
        }
        _ = await (adapter as? any HarnessHistoryFreeSessionConfiguring)?.keepNoHistory(for: localID)

        var fullPrompt = prompt
        if let configuring = adapter as? any HarnessYardletInstructionsConfiguring,
           descriptor.bot.separateInstructions {
            await configuring.setYardletInstructions(YardletInstructionsDelivery(text: system), for: localID)
        } else {
            fullPrompt = system + "\n\n" + prompt
        }

        try Task.checkCancellation()
        let handle = try await adapter.createSession(CreateHarnessSessionRequest(
            localSessionID: localID, workspaceURL: workspace, initialPrompt: nil
        ))
        let log = HarnessBotEventLog()
        await log.follow(await adapter.events(for: handle))
        let start = await log.settledCount()

        let cleanup: @Sendable () async -> Void = {
            await log.close()
            await adapter.close(handle)
        }

        let result: BotTurnResult
        do {
            result = try await withTaskCancellationHandler {
                try Task.checkCancellation()
                try await adapter.send(fullPrompt, to: handle)
                return await Self.collect(from: start, log: log, adapter: adapter, handle: handle, timeout: turnTimeout)
            } onCancel: {
                Task {
                    try? await adapter.interrupt(handle)
                    await log.close()
                    await adapter.close(handle)
                }
            }
        } catch {
            await cleanup()
            throw error
        }
        await cleanup()

        if Task.isCancelled || result.outcome == .cancelled { throw CancellationError() }
        if case let .failed(reason) = result.outcome { throw MailAIDraftError.failed(reason) }
        let cleaned = MailAIDraftPrompt.cleanDraft(result.reply)
        guard !cleaned.isEmpty else { throw MailAIDraftError.emptyDraft }
        return cleaned
    }

    private static func collect(from start: Int, log: HarnessBotEventLog, adapter: any HarnessAdapter,
                                handle: HarnessSessionHandle, timeout: Duration) async -> BotTurnResult {
        await withTaskGroup(of: BotTurnResult?.self) { group in
            group.addTask {
                var turn = HarnessBotTurnReading()
                var index = start
                while let event = await log.event(at: index) {
                    index += 1
                    if case let .permissionRequested(request) = event.payload {
                        try? await adapter.respond(to: request.id, decision: .deny, in: handle)
                    }
                    if let done = turn.read(event) { return done }
                }
                if Task.isCancelled { return BotTurnResult(outcome: .cancelled, reply: "") }
                return turn.ended(L10n.string("The agent stopped before finishing the draft."))
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                guard !Task.isCancelled else { return nil }
                try? await adapter.interrupt(handle)
                return BotTurnResult(outcome: .failed(L10n.string("Drafting timed out.")), reply: "")
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? BotTurnResult(outcome: .cancelled, reply: "")
        }
    }
}
