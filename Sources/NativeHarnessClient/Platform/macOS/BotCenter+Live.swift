import AppKit
import Foundation

extension BotCenter {
    static let stateFileName = "bot-state.sqlite3"

    static func live(model: AppModel) -> BotCenter? {
        guard let root = try? YardletProduct.storageRootURL() else { return nil }
        guard let state = try? BotStateStore(url: root.appending(path: stateFileName)) else { return nil }
        let definitions = BotDefinitionStore(dataRoot: root, state: state)
        let broker = MacAgentToolService.shared.broker
        let runner = HarnessBotRunner(
            adapterSource: { [weak model] harness, _ in
                guard let model else { throw BotRunnerError.unknownAgent(harness.rawValue) }
                return try await model.botAdapter(for: harness)
            },
            toolServer: { [weak broker] botID, localID, harness in
                await broker?.agentToolServer(forBot: botID, localSessionID: localID, harness: harness)
            },
            releaseTools: { [weak broker] localID in await broker?.releaseAgentTools(for: localID) },
            textTools: { [weak broker] botID, localID, harness in
                await broker?.botTextTools(forBot: botID, localSessionID: localID, harness: harness)
            },
            harnessHome: { botID, harness in BotWorkingFolders.harnessHome(root: root, botID: botID, harnessID: harness.rawValue)
            })
        let device = Host.current().localizedName ?? "Mac"
        let services = Services(
            state: state, definitions: definitions, archive: model.conversationArchive.store, runner: runner,
            workingRoot: root.appending(path: "bot-work", directoryHint: .isDirectory),
            outboxURL: root.appending(path: "bot-outbox.json"), device: device,
            filler: BotRunnerSketchFiller(runner: runner, scratch: root.appending(path: "bot-scratch")),
            imaging: BotFaceImageScaler(),
            drawer: BotFaceDrawer(runner: runner, scratch: root.appending(path: "bot-scratch/faces", directoryHint: .isDirectory)),
            drawingAgents: { [weak model] in
                (model?.runtimeSelections.newTaskDescriptors ?? []).map {
                    BotFaceDrawingAgent(harnessID: $0.id.rawValue, accountID: nil, name: $0.displayName, account: nil)
                }
            },
            agents: { [weak model] in
                (model?.runtimeSelections.newTaskDescriptors ?? []).map {
                    BotAgentChoice(id: $0.id.rawValue, name: $0.displayName)
                }
            },
            mailAccounts: { [weak broker] in
                guard let broker else { return [] }
                let access = BotAccess(BotDefinition(name: "", access: [BotAccessKind.mail.rawValue: .all]))
                return broker.connectors?.botDraftAccounts(for: broker.botConnectorContext(nil, access: access),
                                                           kind: .mail) ?? []
            },
            deviceOnline: { $0 == device },
            draftSender: { [weak broker] botID in
                broker?.botDraftSender(botID: botID, staging: root.appending(path: "bot-outgoing/" + botID))
            },
            channelAllowed: { [weak broker] botID in
                broker?.botDraftChannelCheck(botID: botID) ?? { _ in false }
            },
            instructionFiles: { BotInstructionFiles.read(harnessID: $0) },
            openFile: { NSWorkspace.shared.open($0) })
        let center = BotCenter(services: services)
        center.connect(to: model, broker: broker)
        return center
    }

    private func connect(to model: AppModel, broker: AgentToolBroker) {
        let state = services.state
        tasks = model
        broker.botMessaging = self
        broker.bots = BotToolService(
            store: state,
            draftGate: { [weak self] botID in await self?.gate(for: botID) },
            rulesProposed: { [weak self] proposal in await self?.proposed(proposal) ?? false },
            promisesChanged: { [weak model] in Task { @MainActor in model?.scheduledTasks.dueSourceChanged() } })
        let target: BotPromiseSchedule.Target = { [weak self] botID in self?.target(botID) }
        let capabilities: BotDefinitionSchedule.Capabilities = { [weak self] botID in
            self?.target(botID).flatMap { self?.services.runner.profile(for: $0.harnessID)?.capabilities }
        }
        let deliver: BotPromiseSchedule.Deliver = { [weak self] botID, work in
            await self?.deliverScheduled(botID, work) ?? false
        }
        let sources: [any ScheduleDueSource] = [
            BotPromiseSchedule(store: state, target: target, deliver: deliver),
            BotDefinitionSchedule(store: state, capabilities: capabilities, target: target, deliver: deliver),
            BotTidySchedule(store: state, runner: services.runner, capabilities: capabilities,
                            context: { [weak self] botID in self?.tidyContext(botID) })
        ]
        sources.forEach(model.scheduledTasks.addDueSource)
    }

    func target(_ botID: String) -> BotTarget? {
        (try? services.definitions.active(botID: botID))?.definition.agent.map { BotTarget(harnessID: $0, accountID: nil) }
    }

    func tidyContext(_ botID: String) -> BotMemoryTidyContext? {
        guard let target = target(botID) else { return nil }
        let emptyRoot = services.workingRoot.deletingLastPathComponent().appending(path: "bot-scratch/tidy",
                                                                                   directoryHint: .isDirectory)
        return BotMemoryTidyContext(target: target, emptyRoot: emptyRoot,
                                    log: BotArchiveConversationLog(conversationID: Self.conversationID(botID),
                                                                   store: services.archive))
    }
}

extension AppModel {
    func botAdapter(for harness: HarnessKind) async throws -> any HarnessAdapter {
        guard let runtime = runtimeSelections.selectedURL(for: harness) else {
            throw BotRunnerError.unknownAgent(harness.rawValue)
        }
        return await registry.adapter(for: harness, executableURL: runtime, environmentScope: .native,
                                      connection: connections.selected(for: harness))
    }
}
