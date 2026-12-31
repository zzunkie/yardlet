import Foundation

struct BotOtherAIReply: Equatable, Sendable {
    var result: BotTurnResult
    var seededTokens: Int?
}

@MainActor
final class BotOtherAISessions {
    struct Key: Hashable, Sendable {
        var conversation: String
        var harnessID: String
    }

    private struct Open {
        var session: BotRunnerSession
        var heard: Set<String>
        var emptyFolder: URL?
    }

    private let runner: any BotRunner
    private let scratch: URL
    private var open: [Key: Open] = [:]
    private var tails: [Key: Task<BotOtherAIReply, Never>] = [:]
    private(set) var firstReplies: [Key: BotOtherAIReply] = [:]

    init(runner: any BotRunner, scratch: URL) {
        self.runner = runner
        self.scratch = scratch
    }

    func canCall(_ harnessID: String) -> Bool {
        runner.profile(for: harnessID)?.capabilities.closesEveryWayOut == true
    }

    func isOpen(_ key: Key) -> Bool { open[key] != nil }

    func unheard(_ lines: [BotCallLine], in key: Key) -> [BotCallLine] {
        guard let heard = open[key]?.heard else { return lines }
        return lines.filter { !heard.contains(Self.mark($0)) }
    }

    func ask(_ request: String, heard lines: [BotCallLine], of party: BotParty, in conversation: BotParty,
             folder: URL?, seed: @escaping @MainActor () async -> String) async -> BotOtherAIReply {
        let key = Key(conversation: conversation.key, harnessID: party.id)
        let previous = tails[key]
        let turn = Task { @MainActor [weak self] () -> BotOtherAIReply in
            _ = await previous?.value
            guard let self else { return BotOtherAIReply(result: BotTurnResult(outcome: .cancelled, reply: "")) }
            return await self.turn(request, heard: lines, key: key, name: party.name, conversation: conversation,
                                   folder: folder, seed: seed)
        }
        tails[key] = turn
        let reply = await turn.value
        if tails[key] == turn { tails[key] = nil }
        return reply
    }

    func stop(_ harnessID: String, in conversation: BotParty) async {
        await close(Key(conversation: conversation.key, harnessID: harnessID))
    }

    func close(_ conversation: BotParty) async {
        for key in open.keys where key.conversation == conversation.key { await close(key) }
    }

    func closeAll() async {
        for key in open.keys { await close(key) }
    }

    private func close(_ key: Key) async {
        guard let entry = open.removeValue(forKey: key) else { return }
        await runner.stop(entry.session)
        if let folder = entry.emptyFolder { try? BotFiles.remove(folder) }
    }

    private func turn(_ request: String, heard lines: [BotCallLine], key: Key, name: String, conversation: BotParty,
                      folder: URL?, seed: @MainActor () async -> String) async -> BotOtherAIReply {
        var text = request
        var tokens: Int?
        if open[key] == nil {
            guard let profile = runner.profile(for: key.harnessID), profile.capabilities.closesEveryWayOut else {
                return BotOtherAIReply(result: BotTurnResult(outcome: .failed("this agent cannot be kept read only."),
                                                             reply: ""))
            }
            let policy = HarnessBotSessionPolicy.readOnly(profile.capabilities)
            let empty = policy.readsOnly && folder != nil ? nil : scratch.appending(path: UUID().uuidString,
                                                                                    directoryHint: .isDirectory)
            let working = empty ?? folder ?? scratch
            let role = BotGroupCalls.otherAIRole(name, conversation: conversation.name, readsFolder: empty == nil)
            do {
                if let empty { try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true) }
                var launch = BotRunnerLaunch(botID: BotGroupCalls.otherAIBotID, workingFolder: working,
                                             harnessID: key.harnessID, accountID: nil,
                                             instructions: profile.capabilities.separateInstructions ? role : nil,
                                             policy: policy)
                launch.attachesTools = false
                let session = try await runner.start(launch)
                open[key] = Open(session: session, heard: [], emptyFolder: empty)
            } catch {
                if let empty { try? BotFiles.remove(empty) }
                let reason = (error as? BotRunnerError).map(Self.reason) ?? error.localizedDescription
                return BotOtherAIReply(result: BotTurnResult(outcome: .failed(reason), reply: ""))
            }
            let bundle = await seed()
            tokens = ContextBundleTokenEstimator.estimate(bundle)
            text = BotGroupCalls.seeded(bundle, request: request)
            if !profile.capabilities.separateInstructions { text = role + "\n\n" + text }
        }
        guard let session = open[key]?.session else {
            return BotOtherAIReply(result: BotTurnResult(outcome: .cancelled, reply: ""))
        }
        let result = await runner.send(text, in: session)
        if result.events.contains(.disconnected) || result.events.contains(.sessionUnavailable) {
            await close(key)
        } else {
            open[key]?.heard.formUnion(lines.map(Self.mark))
        }
        let reply = BotOtherAIReply(result: result, seededTokens: tokens)
        if tokens != nil { firstReplies[key] = reply }
        return reply
    }

    private static func mark(_ line: BotCallLine) -> String { line.speaker + "\u{0}" + line.text }

    private static func reason(_ error: BotRunnerError) -> String {
        switch error {
        case let .sessionUnavailable(reason), let .startFailed(reason): reason
        case let .unknownAgent(id): "\(id) is not set up on this computer."
        }
    }
}
