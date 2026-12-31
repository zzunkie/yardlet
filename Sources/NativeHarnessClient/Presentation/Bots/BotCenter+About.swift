import Foundation

struct BotAboutSnapshot: Equatable, Sendable {
    var botID: String
    var name: String
    var face: BotFaceSource
    var device: String
    var agent: String?
    var job: String
    var access: [BotAccessItem]
    var memories: [BotMemory]
    var promises: [BotPromise]
    var activity: [BotActivity]
    var sendByWord: Bool
    var instructionLine: String?
    var usage: BotUsageWeek?

    static let shownLines = 3
}

enum BotAgentSwitch: Equatable, Sendable {
    case done
    case confirm(BotTransferSummary)
    case refused
}

extension BotCenter {
    func about(_ botID: String) -> BotAboutSnapshot? {
        guard let summary = bot(botID), let active = try? services.definitions.active(botID: botID) else { return nil }
        let state = services.state
        let memories = ((try? state.memories(forBot: botID)) ?? []).filter { $0.status == .active }
            .sorted { $0.updatedAt > $1.updatedAt }
        let promises = ((try? state.promises(botID: botID, statuses: [.open])) ?? []).sorted { $0.createdAt > $1.createdAt }
        let activity = ((try? state.activity(botID: botID)) ?? []).filter { BotText.activity($0) != nil }
            .sorted { $0.timestamp > $1.timestamp }
        let line = summary.agent.flatMap { BotInstructionFiles.line(services.instructionFiles($0)) }
        return BotAboutSnapshot(botID: botID, name: summary.name, face: summary.face, device: summary.device,
                                agent: summary.agent, job: active.instructions,
                                access: BotAccessItem.items(in: active.definition.access), memories: memories,
                                promises: promises, activity: activity, sendByWord: active.definition.sendByWord,
                                instructionLine: line, usage: try? state.weeklyUsage(botID: botID))
    }

    func forget(_ memory: BotMemory, in botID: String) {
        _ = try? services.state.forgetMemory(memory.id)
        Task { await reload(botID) }
    }

    func setSendByWord(_ isOn: Bool, botID: String) {
        if isOn {
            _ = try? services.definitions.turnOnSendByWord(botID: botID)
        } else {
            change(botID) { $0.sendByWord = false }
        }
    }

    func rename(_ botID: String, to name: String, face choice: BotFaceChoice?) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        var look: BotLook?
        switch choice {
        case let .creature(creature)?: look = creature.botLook
        case let .image(data, crop)?:
            if let imaging = services.imaging, let folder = try? services.definitions.folder(for: botID) {
                look = try? BotFaceMedia.store(data, crop: crop, in: folder, root: services.definitions.root,
                                               imaging: imaging)
            }
        case nil: break
        }
        change(botID) { definition in
            definition.name = name
            if let look { definition.look = look }
        }
    }

    func changeAccess(_ botID: String, to items: Set<BotAccessItem>) {
        guard let active = try? services.definitions.active(botID: botID),
              let proposal = BotRuleProposal.make(botID: botID, active: active.document, instructions: active.instructions,
                                                  edits: BotRuleEdits(access: BotAccessItem.access(items))) else { return }
        if proposal.needsApproval { _ = proposed(proposal) } else { approve(proposal) }
    }

    func changeJob(_ botID: String, to job: String) {
        guard let active = try? services.definitions.active(botID: botID),
              let proposal = BotRuleProposal.make(botID: botID, active: active.document, instructions: active.instructions,
                                                  edits: BotRuleEdits(job: job)) else { return }
        approve(proposal)
    }

    func changeAgent(_ botID: String, to harnessID: String) async -> BotAgentSwitch {
        guard let runtime = await runtime(for: botID) else {
            change(botID) { $0.agent = harnessID }
            return .done
        }
        do {
            switch try await runtime.changeAgent(to: BotTarget(harnessID: harnessID, accountID: nil)) {
            case .unchanged, .scheduled:
                change(botID) { $0.agent = harnessID }
                return .done
            case let .needsConfirmation(summary):
                return .confirm(summary)
            }
        } catch {
            return .refused
        }
    }

    func confirmAgent(_ botID: String, to harnessID: String) async -> Bool {
        guard let runtime = runtimes[botID], (try? await runtime.confirmTransfer()) == true else { return false }
        change(botID) { $0.agent = harnessID }
        return true
    }

    func startFresh(_ botID: String) async {
        guard let runtime = await runtime(for: botID) else { return }
        await runtime.startFresh()
    }

    func deletionPreview(_ botID: String) -> BotDeletionPreview? {
        try? services.definitions.deletionPreview(botID: botID)
    }

    func delete(_ preview: BotDeletionPreview) async {
        let botID = preview.botID
        if let runtime = runtimes.removeValue(forKey: botID) { await runtime.stop() }
        gates[botID] = nil
        closeCalls(in: .bot(botID, name: ""), deletes: false)
        try? services.definitions.deleteBot(preview)
        forget(botID)
        reloadBots()
    }

    func openFile(_ botID: String) {
        guard let folder = try? services.definitions.folder(for: botID) else { return }
        services.openFile(folder.appending(path: BotDefinitionFiles.definition))
    }

    func change(_ botID: String, _ edit: (inout BotDefinition) -> Void) {
        let definitions = services.definitions
        guard let active = try? definitions.active(botID: botID) else { return }
        var document = active.document
        document.update(edit)
        guard let status = try? definitions.save(document, instructions: active.instructions, botID: botID) else { return }
        if status.outcome == .pendingApproval, let pending = status.pending {
            _ = try? definitions.approvePending(botID: botID, contentHash: pending.snapshot.contentHash)
        }
        reloadBots()
    }
}
