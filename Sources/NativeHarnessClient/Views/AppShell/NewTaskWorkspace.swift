import SwiftUI

struct NewTaskWorkspace<Home: View>: View {
    let draft: NewTaskDraft
    @Bindable var workspaceState: TaskWorkspaceState
    var focusedSurface: FocusState<TaskSurface?>.Binding
    var sidePanelTasks: SidePanelTaskServices? = nil
    @ViewBuilder let home: () -> Home
    @Environment(\.terminalShellLaunch) private var terminalShellLaunch
    @AppStorage(TerminalLocation.key) private var terminalLocation = TerminalLocation.bottom.rawValue

    private typealias Navigation = TaskSurfaceNavigationProjection

    private var panels: Navigation.PanelState { workspaceState.panels }

    private var folder: URL {
        draft.workspaceURL ?? FileManager.default.homeDirectoryForCurrentUser
    }

    var body: some View {
        TaskWorkspaceLayout(
            showsTrailing: panels.trailingSurfaceID != nil,
            showsTerminal: panels.isTerminalPresented,
            preferences: $workspaceState.layout,
            onReturnToChat: closeSidePanel,
            onCloseTrailing: closeSidePanel,
            onCloseTerminal: closeTerminal,
            chat: { home().clearOfFloatingPanel() },
            rail: { EmptyView() },
            trailing: { trailing.environment(\.workSurfaceNavigation, navigation) },
            bottom: { terminal(inSidePanel: false) }
        )
        .onDisappear { workspaceState.leaveTerminal() }
        .onChange(of: terminalLocation, initial: true) { _, raw in
            workspaceState.setPanels(Navigation.relocatingTerminal(panels, to: TerminalLocation(rawValue: raw) ?? .bottom))
        }
    }

    @ViewBuilder
    private var trailing: some View {
        let shown = panels.trailingSurfaceID
        if shown == Navigation.launcherID {
            SidePanelLauncher(
                workspaceURL: folder, choices: TaskSidePanelTabs.draftChoices,
                pages: { [workspaceState] in
                    TaskSidePanelTabs.visitedPageTabs(workspaceState.browserTabs,
                                                      icons: workspaceState.browserClient?.addressHistory,
                                                      limit: SidePanelLauncherList.pageCount)
                },
                tasks: { [sidePanelTasks] in sidePanelTasks?.choiceTabs() ?? [] },
                onOpen: open, onOpenPage: openPage,
                onRemovePage: { workspaceState.browserTabs.removeVisited($0) },
                onClose: { closeTab(Navigation.launcherID) })
        } else if let shown, let taskID = Navigation.taskID(inTab: shown) {
            if let sidePanelTasks, let record = sidePanelTasks.record(taskID) {
                sidePanelTasks.tab(record) { closeTab(shown) }
            } else {
                Color.clear.onAppear { closeTab(shown) }
            }
        } else if let tab = workspaceState.shownFileTab {
            TaskFilesPane(workspaceURL: folder, workspace: workspaceState, tab: tab, onClose: { closeTab(tab.id) },
                          openInBrowser: { openPage($0.absoluteString) })
                .id(folder)
        } else if let key = Navigation.browserKey(inTab: shown) {
            browser(key)
        } else if shown == Navigation.terminalID {
            terminal(inSidePanel: true)
        } else if let shown {
            Color.clear.onAppear { closeTab(shown) }
        }
    }

    @ViewBuilder
    private func browser(_ key: UUID) -> some View {
        if let client = workspaceState.browserClient {
            BrowserHostPane(session: TaskWorkspaceStore.draftID, key: key, workspace: workspaceState, client: client,
                            workspaceURL: folder, onNewTab: openNewBrowserTab,
                            onCloseTab: { closeTab(Navigation.browserTabID($0)) },
                            onShowTab: { showTab(Navigation.browserTabID($0)) })
                .id(ObjectIdentifier(workspaceState.browserTabs))
        } else {
            BrowserPane(workspaceURL: folder, model: workspaceState.browserTabs.preview(for: key),
                        onClose: { closeTab(Navigation.browserTabID(key)) })
                .id(key)
        }
    }

    private func openNewBrowserTab() {
        guard workspaceState.openBrowserTab() != nil else { return NSSound.beep() }
        workspaceState.keyboardFocus.move(to: .browser)
    }

    private func openPage(_ address: String) {
        guard let url = URL(string: address), workspaceState.openBrowserPage(url) else { return NSSound.beep() }
        workspaceState.keyboardFocus.move(to: .browser)
    }

    private func terminal(inSidePanel: Bool) -> some View {
        let _ = workspaceState.terminalRevision
        let session = workspaceState.terminal(in: folder, launch: terminalShellLaunch, taskID: nil)
        return TerminalPane(
            session: session,
            tabs: TerminalTabsContext(workspace: workspaceState, folder: folder, launch: terminalShellLaunch, taskID: nil),
            startsAutomatically: workspaceState.terminalStartRequested,
            folder: TerminalFolderContext(folders: [folder], restart: {
                workspaceState.restartTerminal(in: folder, launch: terminalShellLaunch, taskID: nil)
            }),
            onAttachSelection: { selection, title in
                TerminalSelectionText.attach(selection, from: title, to: draft)
                workspaceState.keyboardFocus.move(to: .chat)
            },
            isInSidePanel: inSidePanel,
            onClose: closeTerminal
        )
        .id(ObjectIdentifier(session))
    }

    private var navigation: WorkSurfaceNavigation {
        let tasks = sidePanelTasks
        let filePaths = workspaceState.openFilePaths
        return WorkSurfaceNavigation(
            tabs: panels.trailingTabs.compactMap { id in
                if let taskID = Navigation.taskID(inTab: id) {
                    return tasks?.record(taskID).map { TaskSidePanelTabs.taskTab($0) }
                }
                return TaskSidePanelTabs.tab(id, filePaths: filePaths, browserTabs: workspaceState.browserTabs)
            },
            activeID: panels.trailingSurfaceID,
            choices: TaskSidePanelTabs.draftChoices,
            taskChoices: { tasks?.choiceTabs(limit: SidePanelLauncherList.menuCount) ?? [] },
            select: { id in showTab(id) },
            open: { id in open(id) },
            closeTab: { id in closeTab(id) },
            closeTabs: { ids in closeTabs(ids) },
            closePanel: closeSidePanel,
            browserMenu: .make(for: workspaceState),
            owner: TaskWorkspaceStore.draftID
        )
    }

    private func showTab(_ id: String) {
        workspaceState.setPanels(Navigation.showing(id, in: panels))
        workspaceState.keyboardFocus.move(to: .visibleContent(in: workspaceState.panels))
    }

    private func open(_ id: String) {
        if id == Navigation.browserChoiceID { return openNewBrowserTab() }
        guard id == TaskSurface.terminal.rawValue else { return showTab(id) }
        var next = panels
        if next.trailingSurfaceID == Navigation.launcherID {
            next = Navigation.closingTrailingTab(Navigation.launcherID, in: next)
        }
        workspaceState.setPanels(Navigation.showingTerminal(in: next, at: TerminalLocation(rawValue: terminalLocation) ?? .bottom))
        workspaceState.keyboardFocus.move(to: .terminal)
    }

    private func closeTab(_ id: String) {
        closeTabs([id])
    }

    private func closeTabs(_ ids: [String]) {
        workspaceState.closeSidePanelTabs(ids)
        focusedSurface.wrappedValue = nil
        workspaceState.keyboardFocus.move(to: .visibleContent(in: workspaceState.panels))
    }

    private func closeSidePanel() {
        workspaceState.setPanels(Navigation.hidingTrailing(panels))
        focusedSurface.wrappedValue = nil
        workspaceState.keyboardFocus.move(to: .visibleContent(in: workspaceState.panels))
    }

    private func closeTerminal() {
        workspaceState.setPanels(Navigation.hidingTerminal(panels))
        focusedSurface.wrappedValue = nil
        workspaceState.keyboardFocus.move(to: .visibleContent(in: workspaceState.panels))
    }
}
