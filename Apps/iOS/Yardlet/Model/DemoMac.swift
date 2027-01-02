import Foundation
import YardletRemote
import YardletRemoteFixtureSupport

actor DemoMac {
    struct Failure: Error {}

    private var server: RemoteServer?
    private var listener: RemoteSecureListener?
    private var folder: URL?
    private var bridge: DemoBridge?

    func start() async throws -> RemoteSecurePairingURL {
        let identity = RemoteIdentity.generate()
        let folder = FileManager.default.temporaryDirectory.appending(path: "demo-mac-\(UUID().uuidString)",
                                                                    directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        self.folder = folder
        let bridge = DemoBridge(RemoteFixtureBridge(filesFolder: folder.appending(path: "files", directoryHint: .isDirectory)))
        self.bridge = bridge
        var configuration = RemoteServer.Configuration(server: RemoteServerInfo(name: "Demo Mac", appVersion: "demo"),
                                                       macKey: identity.noise.publicKey)
        configuration.uploadDirectory = folder.appending(path: "uploads", directoryHint: .isDirectory)
        let server = RemoteServer(configuration: configuration, bridge: bridge, devices: RemoteDeviceStore(fileURL: nil))
        await server.start()
        let secret = Data((0..<32).map { _ in UInt8.random(in: .min ... .max) })
        _ = await server.openPairing(secret: secret, lifetime: 24 * 3600, isSingleUse: false)
        self.server = server

        let listener = RemoteSecureListener(server: server, staticKey: identity.noise, port: 0, advertisement: nil,
                                            loopbackOnly: true)
        let (states, continuation) = AsyncStream<RemoteSecureListener.State>.makeStream()
        listener.onStateChange = { continuation.yield($0) }
        listener.start()
        self.listener = listener
        for await state in states {
            switch state {
            case let .ready(port):
                let host = "127.0.0.1:\(port)"
                await server.setDirectory(direct: [host], relay: nil)
                return RemoteSecurePairingURL(macKey: identity.noise.publicKey, secret: secret, name: "Demo Mac",
                                              hosts: [host])
            case .failed:
                throw Failure()
            default:
                continue
            }
        }
        throw Failure()
    }

    func waitingApproval() async -> RemoteEvent? {
        guard let snapshot = await bridge?.snapshot(),
              let task = snapshot.tasks.first(where: {
                  $0.attention == .waiting && $0.pendingRequest == .approval && ($0.pendingKind ?? "approval") == "approval"
              }),
              let requestID = snapshot.newestRequestIDs[task.id] else { return nil }
        var event = RemoteEvent(.attention)
        event.taskId = task.id
        event.title = task.title
        event.projectName = snapshot.projects.first { $0.id == task.projectId }?.name
        event.harnessName = task.harnessName
        event.state = .waiting
        event.previousState = .active
        event.indicator = task.indicator
        event.pendingRequest = .approval
        event.pendingKind = task.pendingKind
        event.requestId = requestID
        event.summary = snapshot.requestSummaries[task.id] ?? task.pendingSummary
        event.macName = "Demo Mac"
        return event
    }

    func stop() {
        listener?.stop()
        listener = nil
        server = nil
        bridge = nil
        if let folder { try? FileManager.default.removeItem(at: folder) }
        folder = nil
    }
}

final class DemoBridge: RemoteBridge {
    private let fixture: RemoteFixtureBridge
    private let switching = DemoHarnessSwitch()
    private let changes = DemoChanges()

    init(_ fixture: RemoteFixtureBridge) {
        self.fixture = fixture
    }

    func setChangeHandler(_ handler: @escaping @Sendable (RemoteBridgeChange) -> Void) async {
        await changes.set(handler)
        await fixture.setChangeHandler(handler)
    }

    func snapshot() async -> RemoteSnapshot {
        var snapshot = await fixture.snapshot()
        snapshot.tasks = await switching.tasks(snapshot.tasks)
        snapshot.composerExtensions = true
        snapshot.harnessSwitch = true
        return snapshot
    }

    func conversation(of taskID: String) async -> RemoteConversation? {
        await conversation(of: taskID, detail: .basic)
    }

    func conversation(of taskID: String, detail: RemoteConversationDetail) async -> RemoteConversation? {
        guard let conversation = await fixture.conversation(of: taskID, detail: detail) else { return nil }
        return await switching.marked(Self.local(conversation), of: taskID)
    }

    func harnessSwitch(taskID: String, _ action: RemoteHarnessSwitchAction,
                       permit: RemoteHarnessSwitchPermit) async -> Result<RemoteHarnessSwitchAnswer, RemoteError> {
        guard let task = await fixtureTask(taskID) else { return .failure(RemoteError(.notFound)) }
        switch await switching.act(action, on: task) {
        case let .success(answer):
            guard action.isCommand else { return .success(answer) }
            var answer = answer
            answer.state = RemoteComposerState(harnessSwitch: await switching.state(of: task))
            await changes.send(.tasks)
            await changes.send(.taskSettings(taskID))
            return .success(answer)
        case let .failure(error):
            return .failure(error)
        }
    }

    private func fixtureTask(_ taskID: String) async -> RemoteTask? {
        await fixture.snapshot().tasks.first { $0.id == taskID }
    }

    func prepareConversation(of taskID: String) async { await fixture.prepareConversation(of: taskID) }
    func loadEarlierConversation(of taskID: String) async { await fixture.loadEarlierConversation(of: taskID) }
    func perform(_ command: RemoteCommand) async -> RemoteError? {
        guard case let .sendMessage(taskID, _, _, _, _) = command else { return await fixture.perform(command) }
        let turns = await fixture.conversation(of: taskID)?.turns.count ?? 0
        let refusal = await fixture.perform(command)
        if refusal == nil {
            await switching.sent(to: taskID, turns: turns)
            await changes.send(.tasks)
            await changes.send(.composerState(taskID))
        }
        return refusal
    }
    func setWatchedTasks(_ taskIDs: Set<String>) async { await fixture.setWatchedTasks(taskIDs) }
    func createTask(_ start: RemoteTaskStart) async -> Result<String, RemoteError> { await fixture.createTask(start) }

    func itemDetail(taskID: String, itemID: String) async -> Result<RemoteItemDetail, RemoteError> {
        await fixture.itemDetail(taskID: taskID, itemID: itemID)
    }

    func newTaskOptions(projectID: String?, harness: String?,
                        settings: [String: String]) async -> Result<RemoteNewTaskOptions, RemoteError> {
        (await fixture.newTaskOptions(projectID: projectID, harness: harness, settings: settings)).map { options in
            var options = options
            options.settings = options.settings.map(Self.local)
            return options
        }
    }

    func suggestionOptions(taskID: String, suggestionID: String, harness: String?, settings: [String: String],
                           projectID: String?, accountID: String?,
                           composer: Bool) async -> Result<RemoteNewTaskOptions, RemoteError> {
        (await fixture.suggestionOptions(taskID: taskID, suggestionID: suggestionID, harness: harness, settings: settings,
                                         projectID: projectID, accountID: accountID, composer: composer)).map { options in
            var options = options
            options.settings = options.settings.map(Self.local)
            return options
        }
    }

    func limitAccounts(taskID: String) async -> Result<[RemoteAccount], RemoteError> {
        await fixture.limitAccounts(taskID: taskID)
    }

    func subtask(taskID: String, activityID: String, stop: Bool) async -> Result<RemoteSubtaskTranscript, RemoteError> {
        await fixture.subtask(taskID: taskID, activityID: activityID, stop: stop)
    }

    func scheduledTasks() async -> Result<[RemoteSchedule], RemoteError> { await fixture.scheduledTasks() }
    func taskOutputs(taskID: String) async -> Result<[RemoteOutput], RemoteError> { await fixture.taskOutputs(taskID: taskID) }
    func fileScope(taskID: String) async -> Result<RemoteFileScope, RemoteError> { await fixture.fileScope(taskID: taskID) }

    func taskSettings(taskID: String, prepare: Bool) async -> Result<[RemoteSetting], RemoteError> {
        if let task = await fixtureTask(taskID), let settings = await switching.settings(for: task) {
            return .success(settings.map(Self.local))
        }
        return (await fixture.taskSettings(taskID: taskID, prepare: prepare)).map { $0.map(Self.local) }
    }

    func setTaskSetting(taskID: String, setting: String, value: String,
                        confirmed: Bool) async -> Result<[RemoteSetting], RemoteError> {
        if let task = await fixtureTask(taskID),
           let result = await switching.setSetting(setting, value: value, confirmed: confirmed, on: task) {
            if case .success = result { await changes.send(.taskSettings(taskID)) }
            return result.map { $0.map(Self.local) }
        }
        return (await fixture.setTaskSetting(taskID: taskID, setting: setting, value: value, confirmed: confirmed))
            .map { $0.map(Self.local) }
    }

    func composerCommands(taskID: String) async -> Result<[RemoteComposerCommand], RemoteError> {
        (await fixture.composerCommands(taskID: taskID)).map { $0.map(Self.local) }
    }

    func runComposerCommand(taskID: String, command: String, arguments: String?) async -> Result<String?, RemoteError> {
        await fixture.runComposerCommand(taskID: taskID, command: command, arguments: arguments)
    }

    func forkTask(taskID: String, turnID: String?) async -> Result<String, RemoteError> {
        await fixture.forkTask(taskID: taskID, turnID: turnID)
    }

    func composerState(taskID: String) async -> Result<RemoteComposerState, RemoteError> {
        guard let task = await fixtureTask(taskID) else { return .failure(RemoteError(.notFound)) }
        return .success(RemoteComposerState(harnessSwitch: await switching.state(of: task)))
    }

    func composerAction(taskID: String, action: String, itemID: String?,
                        value: String?) async -> Result<RemoteComposerState, RemoteError> {
        await fixture.composerAction(taskID: taskID, action: action, itemID: itemID, value: value)
    }

    func browserTabs(taskID: String) async -> Result<[RemoteBrowserTab], RemoteError> {
        await fixture.browserTabs(taskID: taskID)
    }

    func browserTabList(taskID: String) async -> Result<[RemoteBrowserTab], RemoteError> {
        await fixture.browserTabList(taskID: taskID)
    }

    func setWatchedTabs(_ watches: Set<RemoteTabWatch>) async { await fixture.setWatchedTabs(watches) }

    func captureTab(taskID: String, tabID: String, maxWidth: Int, maxHeight: Int) async -> Result<RemoteTabFrame, RemoteError> {
        await fixture.captureTab(taskID: taskID, tabID: tabID, maxWidth: maxWidth, maxHeight: maxHeight)
    }

    func tabInput(taskID: String, tabID: String, input: RemoteTabInput, permit: RemoteTabPermit) async -> RemoteError? {
        await fixture.tabInput(taskID: taskID, tabID: tabID, input: input, permit: permit)
    }

    func answerTabPermission(taskID: String, tabID: String, prompt: Int, answer: RemoteTabPermissionAnswer,
                             permit: RemoteTabPermit) async -> Result<RemoteTabPermission, RemoteError> {
        await fixture.answerTabPermission(taskID: taskID, tabID: tabID, prompt: prompt, answer: answer, permit: permit)
    }

    func takeTabControl(taskID: String, tabID: String, permit: RemoteTabPermit) async -> RemoteError? {
        await fixture.takeTabControl(taskID: taskID, tabID: tabID, permit: permit)
    }

    func fillCode(taskID: String, requestID: String, tabID: String, code: String) async -> Result<String, RemoteError> {
        await fixture.fillCode(taskID: taskID, requestID: requestID, tabID: tabID, code: code)
    }

    static func local(_ setting: RemoteSetting) -> RemoteSetting {
        var setting = setting
        setting.name = word(setting.name)
        setting.title = setting.title.map(word)
        setting.note = setting.note.map(word)
        setting.choices = setting.choices.map { choice in
            var choice = choice
            choice.name = word(choice.name)
            choice.description = choice.description.map(word)
            choice.confirm = choice.confirm.map {
                RemoteSetting.Confirmation(title: word($0.title), message: word($0.message), button: word($0.button))
            }
            return choice
        }
        return setting
    }

    static func local(_ command: RemoteComposerCommand) -> RemoteComposerCommand {
        var command = command
        command.title = command.title.map(word)
        command.description = command.description.map(word)
        return command
    }

    static func local(_ conversation: RemoteConversation) -> RemoteConversation {
        var conversation = conversation
        conversation.turns = conversation.turns.map { turn in
            var turn = turn
            turn.items = turn.items.map { item in
                guard item.choices != nil || item.optionTitles != nil else { return item }
                var item = item
                item.choices = item.choices?.map { choice in
                    var choice = choice
                    choice.title = word(choice.title)
                    return choice
                }
                item.optionTitles = item.optionTitles?.mapValues(word)
                return item
            }
            return turn
        }
        return conversation
    }

    static func word(_ text: String) -> String {
        let saved = "Always allow in this project (saved to "
        if text.hasPrefix(saved), text.hasSuffix(")") {
            let path = String(text.dropFirst(saved.count).dropLast())
            let format = NSLocalizedString("Always allow in this project (saved to %@)", tableName: "Demo", comment: "")
            return String(format: format, path)
        }
        return NSLocalizedString(text, tableName: "Demo", comment: "")
    }
}

private actor DemoChanges {
    private var handler: (@Sendable (RemoteBridgeChange) -> Void)?

    func set(_ handler: @escaping @Sendable (RemoteBridgeChange) -> Void) {
        self.handler = handler
    }

    func send(_ change: RemoteBridgeChange) {
        handler?(change)
    }
}
