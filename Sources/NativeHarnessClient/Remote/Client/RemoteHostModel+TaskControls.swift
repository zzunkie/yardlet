import Foundation
import YardletRemote

extension RemoteHostModel {
    func readTaskSettings(_ taskID: String, prepare: Bool = false, modelsOnly: Bool = false) async {
        guard taskControls, isConnected else { return }
        takeTaskSettings(await response(to: .taskSettings(taskID: taskID, prepare: prepare, modelsOnly: modelsOnly)), of: taskID)
    }

    func requestTaskSettings(_ taskID: String) {
        guard taskControls, isConnected else { return }
        requestInOrder(.taskSettings(taskID: taskID, prepare: false, modelsOnly: false)) { [weak self] response in
            self?.takeTaskSettings(response, of: taskID)
        }
    }

    private func takeTaskSettings(_ response: RemoteResponse, of taskID: String) {
        guard response.ok, conversations[taskID] != nil else { return }
        let settings = response.settings ?? []
        if taskSettings[taskID] != settings { taskSettings[taskID] = settings }
    }

    func setTaskSetting(_ taskID: String, id: String, value: String, confirmed: Bool) {
        let number = settingPicks[taskID, default: .init()].pick(id, value), pressed = ContinuousClock.now
        let request = RemoteRequest.setTaskSetting(taskID: taskID, setting: id, value: value, confirmed: confirmed)
        requestInOrder(request) { [weak self] response in
            guard let self else { return }
            let before = taskSettings[taskID] ?? [], after = response.ok ? response.settings ?? [] : before
            let end = settingPicks[taskID]?.end(number, isTaken: response.ok, before: before, after: after)
            if response.ok, conversations[taskID] != nil { taskSettings[taskID] = after }
            if settingPicks[taskID]?.isEmpty == true { settingPicks[taskID] = nil }
            switch end {
            case .refused: refuse(request, response.error)
            case .unchanged:
                let isSlow = ContinuousClock.now - pressed >= Self.slowSetting
                refuse(request, isSlow ? RemoteError(.busy) : nil)
            case .holds: taken(request)
            case .passed, nil: break
            }
        }
    }

    private static let slowSetting = Duration.seconds(9)

    func shownTaskSettings(_ taskID: String) -> [RemoteSetting] {
        let settings = taskSettings[taskID] ?? []
        return settingPicks[taskID]?.shown(over: settings) ?? settings
    }

    func chooseTaskSetting(_ taskID: String, _ choice: ComposerSessionChoice) {
        guard case let .providerOption(id, value) = choice,
              let setting = taskSettings[taskID]?.first(where: { $0.id == id }) else { return }
        let confirmed = setting.role == "permission" && setting.choices.first { $0.value == value }?.confirm != nil
        setTaskSetting(taskID, id: id, value: value, confirmed: confirmed)
    }

    func composerCommands(_ taskID: String) async -> [RemoteComposerCommand]? {
        guard taskControls, isConnected else { return nil }
        let response = await response(to: .composerCommands(taskID: taskID))
        return response.ok ? response.commands ?? [] : nil
    }

    func runComposerCommand(_ taskID: String, name: String, arguments: String?,
                            open: (@MainActor (String) -> Void)? = nil) async -> Bool {
        let asked = selection
        let response = await response(to: .runComposerCommand(taskID: taskID, command: name, arguments: arguments))
        guard response.ok else {
            refuse(response.error, of: taskID)
            return false
        }
        commandError = nil
        if let started = response.taskId {
            if let open {
                open(started)
            } else if selection == asked {
                select(.task(started))
            }
        }
        return true
    }

    var refusalForDraft: String? {
        commandError == Self.message(for: Self.notConnected, host: name) ? nil : commandError
    }

    func stopTurn(_ taskID: String) {
        let id = RemoteSidebarMirror.sessionID(for: taskID)
        guard let stop = presses.beginStop(id) else { return }
        let quiet = askingLineWhenQuiet()
        request(.stopTurn(taskID: taskID)) { [weak self] response in
            quiet.cancel()
            guard let self else { return }
            presses.endStop(id, stop, stillRuns: response.ok)
            if !response.ok, response.error?.code != .notRunning { refuse(response.error, of: taskID) }
        }
    }

    func composerCommandsKey(_ taskID: String) -> String {
        "\(taskID)|\(isConnected)|\(taskControls)|\(task(taskID)?.harness ?? "")"
    }

    func editMessage(_ taskID: String, turnID: String, text: String) async -> Bool {
        await perform(.editMessage(taskID: taskID, turnID: turnID, text: text))
    }

    func fork(_ taskID: String, turnID: String?, done: (@MainActor (RemoteResponse) -> Void)? = nil) {
        let place = RemoteForkAsks.Place(taskID: taskID, turnID: turnID,
                                         activity: turnID == nil ? task(taskID)?.lastActivityAt : nil)
        guard let messageID = forkAsks.begin(place) else { return }
        let end = presses.begin(RemoteSidebarMirror.sessionID(for: taskID)), asked = selection
        request(.forkTask(taskID: taskID, turnID: turnID, clientMessageID: messageID)) { [weak self] response in
            guard let self else { return }
            forkAsks.end(place, isAnswered: response.error != Self.notConnected)
            end()
            if let done { return done(response) }
            if response.ok, let forked = response.taskId {
                if selection == asked { select(.task(forked)) }
            } else if !response.ok {
                refuse(response.error, of: taskID)
            }
        }
    }
}
