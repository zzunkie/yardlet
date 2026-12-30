import SwiftUI

extension RemoteHostView {
    var remoteShellPlace: ShellHistory.Place {
        let stop: ShellStop = showsMail ? .mail(shell.mailWindow.selection) : showsCalendar ? .calendar : .tasks
        return ShellHistory.Place(stop: stop, task: windowSelection)
    }

    func remoteShellStep(forward: Bool) -> (() -> Void)? {
        if !forward, !showsMail, !showsCalendar, model.showsSchedules { return tasksGoBack }
        let tasksStep = { forward ? tasksGoForward : tasksGoBack }
        let place = remoteShellPlace
        let can = forward ? shell.history.canGoForward(at: place, tasksCanGoForward: tasksStep() != nil)
            : shell.history.canGoBack(at: place, tasksCanGoBack: tasksStep() != nil)
        guard can else { return nil }
        return {
            let canTasks = tasksStep() != nil
            let step = forward ? shell.history.goForward(from: remoteShellPlace, tasksCanGoForward: canTasks)
                : shell.history.goBack(from: remoteShellPlace, tasksCanGoBack: canTasks)
            switch step {
            case .tasks?:
                tasksStep()?()
            case let .stop(stop, movesTasks)?:
                if movesTasks, !forward { tasksStep()?() }
                restoreRemote(stop)
                if movesTasks, forward { tasksStep()?() }
            case nil:
                return
            }
            shell.history.settle(at: remoteShellPlace)
        }
    }

    private func restoreRemote(_ stop: ShellStop) {
        switch stop {
        case .tasks, .notes:
            model.showsSchedules = false
            shell.section = .tasks
        case let .mail(key):
            if !showsMail { selectSection(.mail) }
            shell.mailWindow.select(key, in: model.mailbox)
        case .calendar:
            if !showsCalendar { selectSection(.calendar) }
        }
    }

    var remoteTopActions: SidebarTopActions {
        let section: ShellSection = showsMail ? .mail : showsCalendar ? .calendar : .tasks
        return SidebarTopActions(
            search: { isPresentingCommandPalette = true },
            new: SidebarNewAction.shown(in: section, canWriteMail: !model.mailbox.accounts.isEmpty),
            perform: { action in
                if action == .mail { writeNewMail() } else { showNewTask() }
            })
    }

    var remotePaletteLayer: some View {
        let palette = RemoteCommandPalette(model: model, commands: taskCommands, showsRail: shownRail)
        return DesignCommandPaletteLayer(palette: DesignCommandPalette(
            items: palette.items, tasks: palette.tasks, taskSearch: palette.taskSearch,
            onSelect: { pendingCommand = $0 },
            close: {
                isPresentingCommandPalette = false
                let command = pendingCommand
                pendingCommand = nil
                restoreSheetFocus { command?.action() }
            }))
    }
}
