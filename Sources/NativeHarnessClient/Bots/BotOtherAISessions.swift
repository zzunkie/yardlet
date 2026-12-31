import Foundation

struct BotOtherAIReply: Equatable, Sendable {
    var result: BotTurnResult
    var seededTokens: Int?
}

@MainActor
final class BotOtherAISessions {
    struct Key: Hashable, Sendable {
        var conversation: String
        var party: String
    }

    private struct Open {
        var session: BotRunnerSession
        var heard: Set<String>
        var emptyFolder: URL?
        var seeded = false
    }

    private struct Ask {
        var request: String
        var lines: [BotCallLine]
        var key: Key
        var harnessID: String
        var owns: Bool
        var name: String
        var conversation: BotParty
        var folder: URL?
    }

    private let runner: any BotRunner
    private let scratch: URL
    private var open: [Key: Open] = [:]
    private var tails: [Key: Task<BotOtherAIReply, Never>] = [:]
    private var epochs: [Key: Int] = [:]
    private(set) var firstReplies: [Key: BotOtherAIReply] = [:]

    init(runner: any BotRunner, scratch: URL) {
        self.runner = runner
        self.scratch = scratch
        try? BotFiles.remove(scratch)
    }

    func canCall(_ harnessID: String) -> Bool {
        runner.profile(for: harnessID)?.capabilities.closesEveryWayOut == true
    }

    func isSeeded(_ key: Key) -> Bool { open[key]?.seeded == true }

    func unheard(_ lines: [BotCallLine], in key: Key) -> [BotCallLine] {
        guard let heard = open[key]?.heard else { return lines }
        return lines.filter { !heard.contains(Self.mark($0)) }
    }

    func ask(_ request: String, heard lines: [BotCallLine], of party: BotParty, harnessID: String,
             in conversation: BotParty, folder: URL?,
             seed: @escaping @MainActor () async -> String) async -> BotOtherAIReply {
        let key = Key(conversation: conversation.key, party: party.key)
        let previous = tails[key]
        let ask = Ask(request: request, lines: lines, key: key, harnessID: harnessID,
                      owns: party.sameParty(conversation), name: party.name, conversation: conversation, folder: folder)
        let turn = Task { @MainActor [weak self] () -> BotOtherAIReply in
            _ = await previous?.value
            guard let self, !Task.isCancelled else { return Self.cancelled }
            return await self.turn(ask, seed: seed)
        }
        tails[key] = turn
        let reply = await turn.value
        if tails[key] == turn { tails[key] = nil }
        return reply
    }

    func stop(_ party: BotParty, in conversation: BotParty) async {
        await close(Key(conversation: conversation.key, party: party.key))
    }

    func close(_ conversation: BotParty) async {
        for key in Set(open.keys).union(tails.keys) where key.conversation == conversation.key { await close(key) }
    }

    func closeAll() async {
        for key in Set(open.keys).union(tails.keys) { await close(key) }
        try? BotFiles.remove(scratch)
    }

    private func close(_ key: Key) async {
        epochs[key, default: 0] += 1
        tails.removeValue(forKey: key)?.cancel()
        guard let entry = open.removeValue(forKey: key) else { return }
        await runner.stop(entry.session)
        if let folder = entry.emptyFolder { try? BotFiles.remove(folder) }
    }

    private func turn(_ ask: Ask, seed: @MainActor () async -> String) async -> BotOtherAIReply {
        let key = ask.key
        let epoch = epochs[key, default: 0]
        guard let profile = runner.profile(for: ask.harnessID), profile.capabilities.closesEveryWayOut else {
            return BotOtherAIReply(result: BotTurnResult(outcome: .failed("this agent cannot be kept read only."),
                                                         reply: ""))
        }
        let policy = HarnessBotSessionPolicy.readOnly(profile.capabilities)
        let readsFolder = policy.readsOnly && ask.folder != nil
        let role = BotGroupCalls.otherAIRole(ask.name, conversation: ask.conversation.name, readsFolder: readsFolder,
                                             owns: ask.owns)
        if open[key] == nil {
            let empty = readsFolder ? nil : scratch.appending(path: UUID().uuidString, directoryHint: .isDirectory)
            do {
                if let empty { try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true) }
                var launch = BotRunnerLaunch(botID: BotGroupCalls.otherAIBotID,
                                             workingFolder: empty ?? ask.folder ?? scratch, harnessID: ask.harnessID,
                                             accountID: nil,
                                             instructions: profile.capabilities.separateInstructions ? role : nil,
                                             policy: policy)
                launch.attachesTools = false
                let session = try await runner.start(launch)
                guard epochs[key, default: 0] == epoch, !Task.isCancelled else {
                    await runner.stop(session)
                    if let empty { try? BotFiles.remove(empty) }
                    return Self.cancelled
                }
                open[key] = Open(session: session, heard: [], emptyFolder: empty)
            } catch {
                if let empty { try? BotFiles.remove(empty) }
                let reason = (error as? BotRunnerError).map(Self.reason) ?? error.localizedDescription
                return BotOtherAIReply(result: BotTurnResult(outcome: .failed(reason), reply: ""))
            }
        }
        var text = ask.request
        var tokens: Int?
        if open[key]?.seeded == false {
            let bundle = await seed()
            tokens = ContextBundleTokenEstimator.estimate(bundle)
            text = BotGroupCalls.seeded(bundle, request: ask.request)
            if !profile.capabilities.separateInstructions { text = role + "\n\n" + text }
        }
        guard epochs[key, default: 0] == epoch, let session = open[key]?.session else { return Self.cancelled }
        let result = await runner.send(text, in: session)
        if result.events.contains(.disconnected) || result.events.contains(.sessionUnavailable) {
            await close(key)
        } else if result.succeeded, epochs[key, default: 0] == epoch {
            open[key]?.heard.formUnion(ask.lines.map(Self.mark))
            open[key]?.seeded = true
        }
        let reply = BotOtherAIReply(result: result, seededTokens: tokens)
        if tokens != nil, result.succeeded { firstReplies[key] = reply }
        return reply
    }

    private static let cancelled = BotOtherAIReply(result: BotTurnResult(outcome: .cancelled, reply: ""))

    private static func mark(_ line: BotCallLine) -> String { line.speaker + "\u{0}" + line.text }

    private static func reason(_ error: BotRunnerError) -> String {
        switch error {
        case let .sessionUnavailable(reason), let .startFailed(reason): reason
        case let .unknownAgent(id): "\(id) is not set up on this computer."
        }
    }
}
