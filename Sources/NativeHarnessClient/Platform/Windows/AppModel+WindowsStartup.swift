import Foundation

extension AppModel {
    func startBackgroundWork(afterFinding newestRuntimes: Task<Void, Never>) {
        guard hasRestoredIndex, !usesVisualFixture else { return }
        Task {
            await newestRuntimes.value
            await continueWorkInterruptedByRestart()
        }
        startHarnessMemorySaver()
        followClaudeContextLimit()
        startRoutingEvaluationLoop()
        Task {
            await newestRuntimes.value
            startScheduledTasks()
            startAccountMoves()
        }
        Task {
            await linkTasksStartedInTheClaudeAppOnce()
            await newestRuntimes.value
            await followSessionListsIfDue()
        }
    }

    func persistBeforeQuit() {
        composerDrafts.persistNow()
        taskWorkspaces.persistNow()
        splits.persistNow()
        StateFileWriter.shared.flush()
        sessionTools.keptRunWriter.flush()
        UserDefaults.yardlet.synchronize()
    }
}
