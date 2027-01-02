import Foundation
import Observation
import YardletRemote

extension AppModelRemoteBridge {

    static func composerOptions(of session: SessionRecord, in model: AppModel) -> ComposerSessionOptions {
        ComposerSessionOptionsProjection.make(
            harness: session.harness, session: session, codexCapabilities: model.composerCodexCapabilities(for: session),
            providerCapabilities: model.composerProviderCapabilities(for: session), providerUsage: nil,
            isAttached: model.isAttached(session.id))
    }

    static func taskSettings(_ options: ComposerSessionOptions) -> [RemoteSetting] {
        var settings: [RemoteSetting] = []
        switch options.mode {
        case .planIndicator?:
            settings.append(RemoteSetting(id: "planMode", name: L10n.string("Plan mode"), value: "plan", choices: [],
                                          role: "plan"))
        case let .selector(selector, canChoose, _)?:
            settings.append(setting(selector, role: "mode", prepares: !canChoose))
        case nil:
            break
        }
        if let permission = options.permission {
            var setting: RemoteSetting
            if let selector = permission.selector {
                setting = self.setting(selector, role: "permission", prepares: !permission.canChoose,
                                       confirmations: permission.confirmations)
            } else {
                setting = RemoteSetting(id: "permissions", name: L10n.string("Permissions"), value: "", choices: [],
                                        role: "permission")
                setting.title = RemoteText.short(permission.title, RemoteText.titleLimit)
            }
            setting.note = RemoteText.short(permission.explanation?.text, RemoteText.detailLimit)
            if permission.isElevated { setting.elevated = true }
            settings.append(setting)
        }
        if let menu = options.model?.menu {
            for (selector, role) in [(menu.model, "model"), (menu.effort, "effort"), (menu.speed, "speed")] {
                if let selector { settings.append(setting(selector, role: role, prepares: !menu.canChoose)) }
            }
        }
        if let limit = options.contextLimit {
            var setting = setting(limit.selector, role: "contextLimit", prepares: false)
            setting.note = RemoteText.short(limit.note, RemoteText.detailLimit)
            settings.append(setting)
        }
        return settings
    }

    private static func setting(_ selector: ProviderCapabilitySelector, role: String, prepares: Bool,
                                confirmations: [String: ComposerPermissionSlot.Confirmation] = [:]) -> RemoteSetting {
        var setting = RemoteSetting(
            id: selector.id, name: RemoteText.short(selector.name, RemoteText.titleLimit) ?? selector.id,
            value: selector.currentValue,
            choices: selector.choices.map { choice in
                RemoteSetting.Choice(
                    value: choice.value, name: RemoteText.short(choice.name, RemoteText.titleLimit) ?? choice.value,
                    description: RemoteText.short(choice.description, RemoteText.detailLimit),
                    confirm: confirmations[choice.value].map {
                        RemoteSetting.Confirmation(title: $0.title, message: $0.message, button: $0.confirm)
                    })
            },
            role: role)
        if prepares { setting.prepare = true }
        return setting
    }

    func taskModelSettings(taskID: String, hasChoices: Bool) async -> Result<[RemoteSetting], RemoteError> {
        guard let model, let session = session(taskID) else { return .failure(RemoteError(.notFound)) }
        await RemoteServer.waitAtMost(10) { @MainActor in
            await model.prepareModelPicker(for: session, hasChoices: hasChoices)
        }
        guard let current = self.session(taskID) else { return .failure(RemoteError(.notFound)) }
        return .success(watchSettings(of: current.id))
    }

    func taskSettings(taskID: String, prepare: Bool) async -> Result<[RemoteSetting], RemoteError> {
        guard let model, let session = session(taskID) else { return .failure(RemoteError(.notFound)) }
        if prepare {
            await RemoteServer.waitAtMost(10) { @MainActor in
                switch ComposerSessionOptionsProjection.wiring(for: session.harness).settings {
                case .codexModels: await model.loadCodexModels(for: session)
                case .providerCapabilities: await model.loadProviderCapabilities(for: session)
                }
            }
        }
        guard let current = self.session(taskID) else { return .failure(RemoteError(.notFound)) }
        return .success(watchSettings(of: current.id))
    }

    func setTaskSetting(taskID: String, setting id: String, value: String,
                        confirmed: Bool) async -> Result<[RemoteSetting], RemoteError> {
        guard let model, let session = session(taskID) else { return .failure(RemoteError(.notFound)) }
        let options = Self.composerOptions(of: session, in: model)
        var found: (selector: ProviderCapabilitySelector, canChoose: Bool, apply: ComposerApplyPath,
                    confirmations: [String: ComposerPermissionSlot.Confirmation])?
        if case let .selector(selector, canChoose, apply)? = options.mode, selector.id == id {
            found = (selector, canChoose, apply, [:])
        } else if let permission = options.permission, let selector = permission.selector, selector.id == id {
            found = (selector, permission.canChoose, permission.apply, permission.confirmations)
        } else if let slot = options.model,
                  let selector = [slot.menu.model, slot.menu.effort, slot.menu.speed].compactMap({ $0 }).first(where: { $0.id == id }) {
            found = (selector, slot.menu.canChoose, slot.apply, [:])
        } else if let limit = options.contextLimit, limit.selector.id == id {
            found = (limit.selector, true, .providerOption, [:])
        }
        guard let found else { return .failure(RemoteError(.notAllowed, "The task's composer has no such setting")) }
        guard found.canChoose else {
            return .failure(RemoteError(.notAllowed, "Read the choices first (taskSettings with prepare)"))
        }
        guard found.selector.choices.contains(where: { $0.value == value }),
              let choice = found.apply.choice(id: id, value: value) else {
            return .failure(RemoteError(.notAllowed, "The menu does not offer that choice now"))
        }
        guard found.confirmations[value] == nil || confirmed else {
            return .failure(RemoteError(.notAllowed, "This choice is confirmed first", reason: .confirmation, setting: id))
        }
        await RemoteServer.waitAtMost(10) { @MainActor in
            switch choice {
            case let .codexModel(selection): await model.selectCodexModel(selection, for: session)
            case let .codexRunLocation(location): await model.selectCodexRunLocation(location, for: session)
            case let .providerOption(id, value): await model.setProviderOption(id, value: value, for: session)
            }
        }
        guard let current = self.session(taskID) else { return .failure(RemoteError(.notFound)) }
        return .success(watchSettings(of: current.id))
    }

    func watchSettings(of id: UUID) -> [RemoteSetting] {
        guard let model else { return [] }
        let read = { [weak self] in
            self?.listedSession(id).map { Self.taskSettings(Self.composerOptions(of: $0, in: model)) } ?? []
        }
        let settings: [RemoteSetting]
        if watchesSettings.contains(id) {
            settings = read()
        } else {
            watchesSettings.insert(id)
            settings = withObservationTracking(read) { [weak self] in
                Task { @MainActor in self?.settingsMayHaveChanged(id) }
            }
        }
        answeredSettings[id] = settings
        return settings
    }

    private func settingsMayHaveChanged(_ id: UUID) {
        watchesSettings.remove(id)
        guard let answered = answeredSettings[id] else { return }
        guard watched.contains(id) else {
            answeredSettings[id] = nil
            return
        }
        if watchSettings(of: id) != answered { changeHandler?(.taskSettings(id.uuidString)) }
    }

    static let codexCommandNames: Set<String> = ["compact", "fork", "new", "plan-mode"]
    static let claudeCommandNames = ["compact", "clear"]
    static let claudeCompactHint = "<optional custom summarization instructions>"

    func composerCommands(taskID: String) async -> Result<[RemoteComposerCommand], RemoteError> {
        guard let model, let session = session(taskID) else { return .failure(RemoteError(.notFound)) }
        await RemoteServer.waitAtMost(10) { @MainActor in
            if session.harness == .codex { await model.prepareCodexComposerCommands(for: session) }
            else if session.harness == .claudeCode, !model.isAttached(session.id) { await model.loadProviderCapabilities(for: session) }
        }
        return .success(Self.commands(of: session, in: model))
    }

    static func commands(of session: SessionRecord, in model: AppModel) -> [RemoteComposerCommand] {
        switch session.harness {
        case .codex:
            return CodexComposerCommands.catalog(codexCommandContext(of: session, in: model)).compactMap { row in
                guard codexCommandNames.contains(row.name) || row.name.hasPrefix("service-tier:") || row.name.hasPrefix("skill:") else { return nil }
                return RemoteComposerCommand(name: row.name, title: row.title, description: RemoteText.short(row.description, RemoteText.detailLimit),
                                             argumentHint: row.name.hasPrefix("skill:") ? "<prompt>" : nil,
                                             group: row.group, runs: !row.name.hasPrefix("skill:"))
            }
        case .claudeCode:
            let listed = model.providerCapabilitiesBySessionID[session.id]?.composerCommands ?? []
            let names = claudeCommandNames + listed.filter { $0.builtin == false && !claudeCommandNames.contains($0.name) }.map(\.name)
            return names.map { name in
                let row = listed.first { $0.name == name }
                let description = row?.description.isEmpty == false ? row?.description : name == "clear"
                    ? L10n.string("Start a new conversation and keep this chat.") : L10n.string("Compact this chat's context")
                let hint = row.map(\.argumentHint) ?? (name == "compact" ? claudeCompactHint : nil)
                return RemoteComposerCommand(name: name, description: RemoteText.short(description, RemoteText.detailLimit),
                                             argumentHint: RemoteText.short(hint, RemoteText.detailLimit))
            }
        default:
            return []
        }
    }

    private static func codexCommandContext(of session: SessionRecord, in model: AppModel) -> CodexComposerCommandContext {
        let capabilities = model.composerCodexCapabilities(for: session)
        let tokenUsage = model.codexPresentationBySessionID[session.id]?.thread?.turns.last(where: { $0.tokenUsage != nil })?
            .tokenUsage ?? model.restoredCodexTokenUsageBySessionID[session.id]
        return CodexComposerCommandContext(
            hasThread: session.providerSessionID != nil, isRunning: isRunning(session), workspaceURL: session.workspaceURL,
            modelCatalog: capabilities.modelCatalog, modes: capabilities.modes, selectedModeID: capabilities.selectedModeID,
            tokenUsage: tokenUsage, skills: capabilities.skills)
    }

    func runComposerCommand(taskID: String, command name: String, arguments: String?) async -> Result<String?, RemoteError> {
        guard let model, let session = session(taskID) else { return .failure(RemoteError(.notFound)) }
        let listed = Self.commands(of: session, in: model)
        guard let command = listed.first(where: { $0.name == name }) else {
            return .failure(RemoteError(.notAllowed, "The task's composer offers no such command here"))
        }
        let isUserCommand = session.harness == .claudeCode && model.providerCapabilitiesBySessionID[session.id]?
            .composerCommands.first(where: { $0.name == name })?.builtin == false
        guard arguments == nil || command.argumentHint != nil || isUserCommand else {
            return .failure(RemoteError(.notAllowed, "/\(name) takes nothing after it"))
        }
        if model.isHeld(session, by: TaskBlocker.holdingOffActions) {
            return .failure(RemoteError(.busy, "The task is changing on the \(HostWords.kind)", reason: .changing))
        }
        if Self.speaksToTheAgent(name),
           model.composerDrafts.tasks.existingDraft(for: session.id)?.editState != nil {
            return .failure(RemoteError(.busy, "A message is being edited on the \(HostWords.kind)", reason: .editing))
        }
        switch model.sendRefusal(for: session) {
        case .heldElsewhere?: return .failure(RemoteError(.busy, "Another app holds this conversation", reason: .otherApp))
        case .folderMissing?: return .failure(RemoteError(.unavailable, "The task's folder no longer exists", reason: .folderMissing))
        case .switchUnsettled?: return .failure(RemoteError(.busy, "The task's last message to another AI is being checked",
                                                            reason: .changing))
        case nil: break
        }
        if Self.speaksToTheAgent(name), model.harnessSwitchHoldsChanges(session) != nil {
            return .failure(RemoteError(.busy, "The task's switch to another AI is not finished", reason: .changing))
        }
        if Self.isRunning(session), name == "compact" || name == "clear" || name == "new" {
            return .failure(RemoteError(.busy, "Available when the turn ends", reason: .running))
        }
        Self.messageAccepted(by: session, in: model)
        switch session.harness {
        case .codex:
            guard let row = CodexComposerCommands.catalog(Self.codexCommandContext(of: session, in: model)).first(where: { $0.name == name }),
                  let codex = CodexComposerCommands.command(for: row, in: Self.codexCommandContext(of: session, in: model)) else {
                return .failure(RemoteError(.notAllowed))
            }
            switch codex {
            case let .skill(name, path):
                let draft = CodexComposerDraft(inputs: [.text(arguments ?? "", textElements: []), .skill(name: name, path: URL(filePath: path))])
                Task { await model.submitCodex(draft, action: .automatic, to: session, returning: .queue) }
                return .success(nil)
            case .fork, .newChat:
                let point: BranchPoint = codex == .fork ? .latest : .start
                guard let started = await model.branch(session, at: point, placement: .sidebarInBackground) else {
                    return .failure(RemoteError(.internal, "The new task did not start"))
                }
                return .success(started.id.uuidString)
            case .compact:
                if !model.followUps.queue(for: session.id).isEmpty {
                    return .failure(RemoteError(.busy, "Messages wait in the task's queue", reason: .queue))
                }
                Task { await model.runCodexComposerCommand(.compact, in: session) }
                return .success(nil)
            default:
                Task { await model.runCodexComposerCommand(codex, in: session) }
                return .success(nil)
            }
        case .claudeCode:
            if name == "clear" {
                guard let started = await model.restartClaudeConversation(session, placement: .sidebarInBackground) else {
                    return .failure(RemoteError(.internal, "The new conversation did not start"))
                }
                return .success(started.id.uuidString)
            }
            let text = ["/\(name)", arguments].compactMap { $0 }.joined(separator: " ")
            Task { await model.send(HarnessUserInput(text: text), to: session, returning: .queue) }
            return .success(nil)
        default:
            return .failure(RemoteError(.notAllowed))
        }
    }

    static func speaksToTheAgent(_ command: String) -> Bool {
        !["clear", "fork", "new", "plan-mode"].contains(command) && !command.hasPrefix("service-tier:")
    }

    private static func isRunning(_ session: SessionRecord) -> Bool {
        session.status == .running || session.status == .waitingForApproval
    }

    static func turnOptions(_ turn: ConversationTurn, canBranch: Bool) -> [String] {
        var options: [String] = []
        if editText(of: turn).map({ $0.count <= RemoteText.userLimit }) == true { options.append("edit") }
        if turn.actions.canFork, canBranch { options.append("fork") }
        if turn.actions.restoreFiles != nil { options.append("restoreFiles") }
        return options
    }

    private static func editText(of turn: ConversationTurn) -> String? {
        if turn.actions.editsTurnInComposer, turn.actions.canEdit, let draft = turn.actions.editDraft { return draft.text }
        return turn.actions.editLatest.map { SentContext.words(in: $0.text) }
    }

    func withTurnOptions(_ conversation: RemoteConversation, presentation: ConversationPresentation,
                         of session: SessionRecord, in model: AppModel) -> RemoteConversation {
        let canBranch = HarnessPresentationPolicy(harness: session.harness).usesCodexTimeline || model.canBranch(session)
        let own = model.harnessSwitchOwnTurns(of: session)
        var offered: [String: (options: [String], actions: ConversationTurnActions)] = [:]
        for turn in presentation.turns {
            guard own.contains(turn) else {
                offered[turn.id] = ([], ConversationTurnActions())
                continue
            }
            let options = Self.turnOptions(turn, canBranch: canBranch)
            offered[turn.id] = (options, turn.actions)
        }
        guard !offered.isEmpty else { return conversation }
        var conversation = conversation
        for index in conversation.turns.indices {
            guard let offer = offered[conversation.turns[index].id],
                  let header = conversation.turns[index].items.firstIndex(where: { $0.kind == .turn }) else { continue }
            let local = offer.actions
            var next = offer.options
            if local.canRetry, (session.status == .ready || session.status == .failed), model.followUps.queue(for: session.id).isEmpty { next.append("retry") }
            conversation.turns[index].items[header].options = next
        }
        return conversation
    }

    static func switchPendingRefusal(of session: SessionRecord, in model: AppModel) -> RemoteError? {
        guard model.harnessSwitchIsPending(session) else { return nil }
        return RemoteError(.busy, "The task's switch to another AI is not finished", reason: .changing)
    }

    func editMessage(taskID: String, turnID: String, text: String) async -> RemoteError? {
        guard let model, let session = session(taskID) else { return RemoteError(.notFound) }
        if let refusal = Self.switchPendingRefusal(of: session, in: model) { return refusal }
        guard let turn = presentation(of: session, in: model).turns.first(where: { $0.id == turnID }),
              model.harnessSwitchOwnTurns(of: session).contains(turn),
              Self.turnOptions(turn, canBranch: true).contains("edit") else {
            return RemoteError(.notAllowed, "This message can no longer be edited")
        }
        if model.composerDrafts.tasks.existingDraft(for: session.id)?.editState != nil {
            return RemoteError(.busy, "A message is being edited on the \(HostWords.kind)", reason: .editing)
        }
        if model.isHeld(session, by: TaskBlocker.holdingOffActions) {
            return RemoteError(.busy, "The task is changing on the \(HostWords.kind)", reason: .changing)
        }
        guard model.followUps.queue(for: session.id).isEmpty else {
            return RemoteError(.busy, "Messages wait in the task's queue", reason: .queue)
        }
        if let refusal = AppModelRemoteBridge.composerRefusal(of: session, in: model) { return refusal }
        if model.harnessSwitchHoldsChanges(session) != nil {
            return RemoteError(.busy, "The task's switch to another AI is not finished", reason: .changing)
        }
        let start: AppModel.ConversationEditStart
        if session.harness == .codex {
            guard let state = model.codexPresentationBySessionID[session.id]?.thread?.turns.first(where: { $0.id == turnID }) else {
                return RemoteError(.notAllowed, "This message can no longer be edited")
            }
            start = .codexTurn(state)
        } else {
            guard let target = turn.actions.editLatest else { return RemoteError(.notAllowed) }
            start = .claudeMessage(target.text)
        }
        if let limit = model.planLimit(for: session) { return RemoteError(.notAllowed, limit.message, reason: .failed) }
        Self.messageAccepted(by: session, in: model)
        if let reason = await model.editMessage(start, to: text, in: session) { return RemoteError(.notAllowed, reason, reason: .failed) }
        return nil
    }

    func forkTask(taskID: String, turnID: String?) async -> Result<String, RemoteError> {
        guard let model, let session = session(taskID) else { return .failure(RemoteError(.notFound)) }
        if let refusal = Self.switchPendingRefusal(of: session, in: model) { return .failure(refusal) }
        let turns = presentation(of: session, in: model).turns
        let canBranch = HarnessPresentationPolicy(harness: session.harness).usesCodexTimeline || model.canBranch(session)
        guard let turn = turnID.map({ id in turns.first { $0.id == id } }) ?? turns.last,
              model.harnessSwitchOwnTurns(of: session).contains(turn),
              Self.turnOptions(turn, canBranch: canBranch).contains("fork") else {
            return .failure(RemoteError(.notAllowed, "This turn cannot be forked now"))
        }
        let point: BranchPoint = HarnessPresentationPolicy(harness: session.harness).usesCodexTimeline ? .turn(turn.id) : .latest
        guard let forked = await model.branch(session, at: point, placement: .sidebarInBackground) else {
            return .failure(RemoteError(.internal, "The fork did not start"))
        }
        return .success(forked.id.uuidString)
    }
}
