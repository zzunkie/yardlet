import Foundation

extension AppModel {
    func startBackgroundWork(afterFinding newestRuntimes: Task<Void, Never>) {
        guard hasRestoredIndex, !usesVisualFixture else { return }
        NetworkWatch.shared.start(reporting: self)
        let usableRuntimes = Task {
            await newestRuntimes.value
            startCLIUpdates()
            if !QABackground.isOn { await cliUpdates?.checkCutOffUpdates() }
        }
        Task {
            await usableRuntimes.value
            await continueWorkInterruptedByRestart()
        }
        startHarnessMemorySaver()
        followClaudeContextLimit()
        resourceMonitor.start()
        if QABackground.readsMail {
            startMailbox()
            startCalendar()
#if DEBUG
            StandInCalendar.follow(calendar)
#endif
        }
        if QABackground.isOn {
#if DEBUG
            StandInAgents.follow(self)
#endif
        } else {
            startPersonalAgentWatch()
        }
        startRoutingEvaluationLoop()
        WindowsLeftMailFiles.removeDaily()
        Task {
            await usableRuntimes.value
            startScheduledTasks()
            startAccountMoves()
            startTokenUsage(watch: WindowsFolderWatcher.watch(while: transcriptsMayGrow()))
            tokenUsage.removeCounts()
        }
        Task {
            await linkTasksStartedInTheClaudeAppOnce()
            await newestRuntimes.value
            await followSessionListsIfDue()
        }
    }

    private func transcriptsMayGrow() -> WindowsFolderWatcher.Need {
        WindowsTranscriptGrowth.need { [weak self] in
            guard let self else { return false }
            return WindowsTranscriptGrowth.isPossible(
                isSeen: self.splitWindows.stores.contains { self.splitWindows.isSeen($0.id) }, isWorking: self.hasRunningWork,
                lastWork: self.store.sessions.map(\.updatedAt).max(), now: Date())
        }
    }

    private func startCLIUpdates() {
        guard cliUpdates == nil else { return }
        let updates = CLIUpdateCenter.live(model: self) { $0.programsReplaced.contains(where: WindowsRunningPrograms.contains) }
        cliUpdates = updates
        if !QABackground.isOn { updates.start() }
    }

    func persistBeforeQuit() {
        projects.persistChanges()
        composerDrafts.persistNow()
        taskWorkspaces.persistNow()
        splitWindows.persistNow()
        finishSavesBeforeQuit()
    }

    func finishSavesBeforeQuit() {
        composerDrafts.persistNow()
        StateFileWriter.shared.finish()
        finishSavingCodexRequests()
        if let preferences = preferences as? WindowsPreferences {
            preferences.writeNow()
        } else {
            preferences.synchronize()
        }
        connectorCenter?.finishSaving()
        sessionTools.keptRunWriter.finish()
        finishStreamedAnswers()
    }
}
