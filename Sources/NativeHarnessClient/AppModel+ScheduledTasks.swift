import Foundation

extension AppModel {
    func wireScheduledTasks() {
        scheduledTasks.start = { [weak self] schedule, trigger, slot in
            guard let self else { return .cancelled }
            return await self.startScheduledRun(schedule, trigger: trigger, slot: slot)
        }
        scheduledTasks.busyReason = { [weak self] schedule in self?.scheduledRunBusyReason(schedule) }
        scheduledTasks.waitReason = { [weak self] schedule in await self?.scheduledRunWaitReason(schedule) }
        scheduledTasks.turnsChanged = { [weak self] in self?.tokenUsage.scheduledTurnsChanged() }
    }

    func startScheduledTasks() {
        guard !usesVisualFixture else { return }
        scheduledTasks.startLoop()
    }

    func scheduledRunBusyReason(_ schedule: ScheduledTask) -> ScheduledTaskRun.SkipReason? {
        switch schedule.destination.mode {
        case .continueTask:
            guard let id = schedule.destination.targetTaskID, store.sessions.contains(where: { $0.id == id }) else {
                return nil
            }
            return canTakeAutoFix(id) && followUps.queue(for: id).allSatisfy { $0.state == .failed } ? nil : .targetBusy
        case .newTask:
            guard let taskID = schedule.state.runs.first(where: schedule.startedNewTask)?.taskID,
                  let task = store.sessions.first(where: { $0.id == taskID }) else { return nil }
            return Self.isWorking(task) ? .previousRunActive : nil
        }
    }

    func scheduledRunWaitReason(_ schedule: ScheduledTask) async -> ScheduleWait.Reason? {
        let destination = schedule.destination
        let target = destination.mode == .continueTask
            ? destination.targetTaskID.flatMap { id in store.sessions.first { $0.id == id } } : nil
        if destination.mode == .continueTask, target == nil { return nil }
        let harness = target?.harness ?? destination.harness
        let model = target.map { Self.modelOption($0.providerOptions, harness: harness) } ?? destination.modelChoice?.model
        if ScheduleRunPolicy.waitsForNetwork(schedule, harness: harness, model: model, now: scheduledTasks.now()),
           await !continuations.canReach(harness) {
            return .network
        }
        guard let folder = target?.workspaceURL ?? destination.workspaceURL else { return nil }
        let isAway = await DiskLook.answer(at: folder) {
            !DiskLook.holdsFolder(folder) && MissingTaskDirectory.isOnUnmountedVolume(folder)
        }
        return isAway ? .drive : nil
    }

    func startScheduledRun(_ schedule: ScheduledTask, trigger: ScheduledTaskRun.Trigger,
                           slot: Date?) async -> ScheduleStartResult {
        guard !Task.isCancelled else { return .cancelled }
        let result: ScheduleStartResult
        switch schedule.destination.mode {
        case .continueTask:
            guard let id = schedule.destination.targetTaskID, let target = store.sessions.first(where: { $0.id == id }) else {
                return .failed(L10n.string("The task this schedule continues is no longer in Yardlet."))
            }
            let account = await moveToAccountWithRoom(target)
            guard !Task.isCancelled else { return .cancelled }
            if let limit = planLimit(for: target) { return .failed(limit.message) }
            let text = schedule.runText(sender: scheduleSenderName(schedule),
                                        relation: TaskMessage.relation(of: schedule.agentTaskID?.uuidString ?? "", to: target))
            guard await scheduledTasks.claimStartingSlot(of: schedule.id) else { return .cancelled }
            switch await deliverAutomatically(text, to: id) {
            case .taken: break
            case let .refused(reason), let .failed(reason):
                return .failed(reason ?? L10n.string("The message could not be sent."))
            }
            result = .started(taskID: id, account: account)
        case .newTask:
            if let path = schedule.destination.workspacePath {
                await RememberedFolders.shared.refresh(URL(filePath: path, directoryHint: .isDirectory))
            }
            var submission: NewTaskDraft.Submission
            switch scheduledSubmission(for: schedule, at: slot ?? scheduledTasks.now()) {
            case let .success(value): submission = value
            case let .failure(failure): return .failed(failure.message)
            }
            submission.isCalledOff = { [scheduledTasks] in scheduledTasks.schedule(id: schedule.id) == nil }
            let harness = submission.harness
            let account = await accountReplacing(
                submission.connection, harness: harness,
                model: Self.modelOption(submission.providerOptions, harness: harness)) {
                automaticAssignmentCandidates(harness: harness, model: nil).map(\.choice)
            }
            if let account { submission.connection = account.connection }
            let waitsForNetwork = ScheduleRunPolicy.waitsForNetwork(
                schedule, harness: harness, model: Self.modelOption(submission.providerOptions, harness: harness),
                now: scheduledTasks.now())
            guard !Task.isCancelled, await scheduledTasks.claimStartingSlot(of: schedule.id) else { return .cancelled }
            let previousError = bootstrapError
            if let profiles = scheduledTasks.browserProfiles {
                let bp = schedule.destination.browserProfile
                if bp == "temporary" {
                    profiles.choose(.temporary, for: submission.taskID)
                } else if let bp, let id = UUID(uuidString: bp), profiles.namedProfile(id) != nil {
                    profiles.choose(.named(id), for: submission.taskID)
                } else {
                    profiles.choose(.shared, for: submission.taskID)
                }
            }
            do {
                guard let created = try await createTask(submission) else {
                    let taskID = submission.taskID
                    scheduledTasks.browserProfiles?.forgetChoice(of: taskID)
                    if store.sessions.contains(where: { $0.id == taskID }) {
                        return await unstarted(errorBySessionID[taskID] ?? L10n.string("The task could not start."),
                                               taskID: taskID, harness: harness, waitsForNetwork: waitsForNetwork)
                    }
                    let error = bootstrapError != previousError ? bootstrapError : nil
                    return await unstarted(error ?? L10n.string("The task could not start."), harness: harness,
                                           waitsForNetwork: waitsForNetwork)
                }
                if let account { accountAssignments.record(account.assignment, for: created.id) }
                result = .started(taskID: created.id, account: account?.assignment)
            } catch {
                scheduledTasks.browserProfiles?.forgetChoice(of: submission.taskID)
                if error is PlanLimit || error is ProviderConnectionError { return .failed(error.localizedDescription) }
                return await unstarted(error.localizedDescription, harness: harness, waitsForNetwork: waitsForNetwork)
            }
        }
        if case let .started(taskID, _) = result, let task = store.sessions.first(where: { $0.id == taskID }) {
            let wasStopped = continuations.unstartedByStop.contains(taskID)
            if wasStopped || Self.isWorking(task) { scheduledTasks.runTurnStarted(for: schedule.id, in: taskID) }
            if wasStopped { scheduledTasks.turnEnded(in: taskID, at: scheduledTasks.now(), as: .stopped) }
        }
        if trigger == .missed, let slot, case let .started(taskID, _) = result,
           !continuations.unstartedByStop.contains(taskID) {
            await announceMissedRun(of: schedule, slot: slot, taskID: taskID)
        }
        return result
    }

    private func unstarted(_ reason: String, taskID: UUID? = nil, harness: HarnessKind,
                           waitsForNetwork: Bool) async -> ScheduleStartResult {
        guard waitsForNetwork else { return .failed(reason, taskID: taskID) }
        if reason == ProviderSignIn.offline(harness) { return .offline(reason, taskID: taskID) }
        return await continuations.canReach(harness) ? .failed(reason, taskID: taskID) : .offline(reason, taskID: taskID)
    }

    struct ScheduleStartFailure: Error, Equatable {
        let message: String
    }

    func scheduledSubmission(for schedule: ScheduledTask, at date: Date) -> Result<NewTaskDraft.Submission, ScheduleStartFailure> {
        let destination = schedule.destination
        let harness = destination.harness
        guard let runtimeURL = runtimeSelections.selectedURL(for: harness) else {
            return .failure(.init(message: L10n.format("%@ is not available in Yardlet.", harness.displayName)))
        }
        let connection: ProviderConnection?
        switch destination.accountID {
        case nil:
            connection = connections.selected(for: harness)
        case AccountChoice.nativeID(for: harness)?:
            connection = nil
        case let id?:
            guard let saved = connections.connections(for: harness).first(where: { $0.id == id }) else {
                return .failure(.init(message: L10n.string("The schedule's account is no longer in Yardlet.")))
            }
            connection = saved
        }
        var folder: URL?
        if let path = destination.workspacePath {
            let place = URL(filePath: path, directoryHint: .isDirectory)
            guard RememberedFolders.shared.isFolder(place) else {
                return .failure(.init(message: L10n.format("The folder %@ is no longer there.", PathRules.current.nativePath(path))))
            }
            folder = place
        }
        let projectID = folder == nil ? nil : projects.project(id: destination.projectID)?.id
        let parent = destination.parentTaskID.flatMap { id in store.sessions.contains { $0.id == id } ? id : nil }
        let text = schedule.runText(sender: scheduleSenderName(schedule),
                                    relation: parent != nil && parent == schedule.agentTaskID ? .parent : .task)
        return .success(NewTaskDraft.Submission(
            originalText: text, attachments: [], harness: harness, workspaceURL: folder,
            projectID: projectID, runtimeURL: runtimeURL, connection: connection,
            startsInNewWorktree: folder != nil && destination.startsInNewWorktree,
            providerOptions: destination.modelChoice?.providerOptions(for: harness) ?? [:],
            titleOverride: ScheduleText.runTitle(schedule.name, at: date),
            selectsTask: false, parentTaskID: parent))
    }

    private func moveToAccountWithRoom(_ task: SessionRecord) async -> AccountAssignment? {
        if movesTasksToAccountsWithRoom, planLimit(for: task) == nil,
           connections.snapshot(for: task.harness, connection: task.connection)?.state != .paymentRequired,
           Date() < task.updatedAt.addingTimeInterval(AccountRouting.promptCacheLifetime) { return nil }
        let account = await accountReplacing(
            task.connection, harness: task.harness, model: Self.modelOption(task.providerOptions, harness: task.harness)) {
            automaticMoveTargets(for: task)
        }
        guard !Task.isCancelled, let account,
              let target = TaskAccountSwitch.target(for: account.connection, harness: task.harness),
              let current = store.sessions.first(where: { $0.id == task.id }),
              canMoveAutomatically(current), settlesForAccountMove(current) else { return nil }
        do { try await changeAccount(of: current, to: target, .automatic) } catch { return nil }
        guard store.sessions.first(where: { $0.id == task.id })?.connection == account.connection else { return nil }
        accountAssignments.record(account.assignment, for: task.id)
        return account.assignment
    }

    private func scheduleSenderName(_ schedule: ScheduledTask) -> String? {
        schedule.agentTaskID.flatMap { id in store.sessions.first { $0.id == id }?.title }
    }

    private func announceMissedRun(of schedule: ScheduledTask, slot: Date, taskID: UUID) async {
        guard (await systemNotificationCenter.authorization()).isDeliverable else { return }
        await systemNotificationCenter.post(SystemNotification(
            title: L10n.string("Scheduled task"),
            body: L10n.format("Scheduled task “%@” missed at %@. Running now.", schedule.name,
                              ScheduleText.moment(slot, relativeTo: scheduledTasks.now())),
            identifier: "yardlet-schedule-\(schedule.id.uuidString)-\(Int(slot.timeIntervalSince1970))",
            target: SystemNotificationTarget(sessionID: taskID)))
    }
}
