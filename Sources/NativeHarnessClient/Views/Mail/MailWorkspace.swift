import SwiftUI

struct MailWorkspace: View {
    let center: MailboxCenter
    @Bindable var window: MailWindowState
    let actions: MailActions
    let panel: TaskWorkspaceState?
    var showsList = true
    var onNewMessage: (() -> Void)? = nil
    var onRefresh: (() -> Void)? = nil
    var googleAccountsMissingFromMail: [String] = []
    var onAddGoogleAccountsToMail: (() -> Void)? = nil
    @Environment(\.taskAreaHeader) private var areaHeader

    var body: some View {
        if NewDesign.isOn {
            MailDesignWorkspace(header: areaHeader, tools: MailDesignTools(center: center, window: window, actions: actions,
                                                                           onNewMessage: newMessage)) { content($0) }
        } else {
            content(areaHeader)
        }
    }

    @ViewBuilder private func content(_ areaHeader: TaskAreaHeader?) -> some View {
        if let panel {
            MailBrowserLayout(panel: panel) { mailSplit }
        } else if let areaHeader {
            VStack(spacing: 0) {
                areaHeader.content
                if !NewDesign.isOn { Rectangle().fill(ParityTheme.separator).frame(height: 1) }
                mailSplit
            }
        } else {
            mailSplit
        }
    }

    private var mailSplit: some View {
        GeometryReader { geometry in
            let hasTrailingPanel = panel?.panels.trailingSurfaceID != nil
            let railWidth: CGFloat = {
                if hasTrailingPanel && geometry.size.width < 740 { return 196 }
                return geometry.size.width < 760 ? 220 : 264
            }()
            HStack(spacing: 0) {
                if showsList {
                    MailListRail(
                        center: center,
                        window: window,
                        onNewMessage: newMessage,
                        onRefresh: {
                            if let onRefresh { onRefresh() } else { Task { await center.refresh() } }
                        },
                        googleAccountsMissingFromMail: onAddGoogleAccountsToMail == nil ? [] : googleAccountsMissingFromMail,
                        onAddGoogleAccountsToMail: onAddGoogleAccountsToMail ?? {}
                    )
                    .frame(width: railWidth)
                    Rectangle().fill(ParityTheme.separator).frame(width: 1)
                }
                MailContent(center: center, window: window, actions: actions)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: center.accounts.map(\.id)) { window.resume(in: center) }
    }

    private func newMessage() {
        if let onNewMessage {
            onNewMessage()
        } else if let account = center.accountForNewMail(in: window.mailbox) {
            window.write(.new, account: account, center: center)
        }
    }
}

private struct MailBrowserLayout<Thread: View>: View {
    @Bindable var panel: TaskWorkspaceState
    @ViewBuilder let thread: () -> Thread

    private typealias Navigation = TaskSurfaceNavigationProjection

    private var folder: URL { FileManager.default.homeDirectoryForCurrentUser }

    var body: some View {
        TaskWorkspaceLayout(
            showsTrailing: panel.panels.trailingSurfaceID != nil,
            showsTerminal: false,
            preferences: $panel.layout,
            onReturnToChat: closePanel,
            onCloseTrailing: closePanel,
            chat: thread,
            rail: { EmptyView() },
            trailing: { trailing.environment(\.workSurfaceNavigation, navigation) },
            bottom: { EmptyView() }
        )
    }

    @ViewBuilder
    private var trailing: some View {
        if let key = Navigation.browserKey(inTab: panel.panels.trailingSurfaceID) {
            if let client = panel.browserClient {
                BrowserHostPane(session: TaskWorkspaceStore.mailID, key: key, workspace: panel, client: client,
                                workspaceURL: folder, onNewTab: openNewTab,
                                onCloseTab: { closeTabs([Navigation.browserTabID($0)]) },
                                onShowTab: { showTab(Navigation.browserTabID($0)) })
                    .id(ObjectIdentifier(panel.browserTabs))
            } else {
                BrowserPane(workspaceURL: folder, model: panel.browserTabs.preview(for: key),
                            onClose: { closeTabs([Navigation.browserTabID(key)]) })
                    .id(key)
            }
        }
    }

    private var navigation: WorkSurfaceNavigation {
        WorkSurfaceNavigation(
            tabs: panel.panels.trailingTabs.compactMap { id in
                Navigation.browserKey(inTab: id).map { TaskSidePanelTabs.browserTab($0, in: panel.browserTabs) }
            },
            activeID: panel.panels.trailingSurfaceID,
            choices: [],
            select: { id in showTab(id) },
            open: { _ in openNewTab() },
            closeTab: { id in closeTabs([id]) },
            closeTabs: { ids in closeTabs(ids) },
            closePanel: closePanel,
            kind: .sidePanel,
            browserMenu: .make(for: panel),
            newTab: WorkSurfaceNewTab(help: L10n.string("New tab"), action: openNewTab)
        )
    }

    private func openNewTab() {
        guard panel.openBrowserTab() != nil else { return NSSound.beep() }
        panel.keyboardFocus.move(to: .browser)
    }

    private func showTab(_ id: String) {
        panel.setPanels(Navigation.showing(id, in: panel.panels))
        panel.keyboardFocus.move(to: .browser)
    }

    private func closeTabs(_ ids: [String]) {
        panel.closeSidePanelTabs(ids)
    }

    private func closePanel() {
        panel.closeSidePanelTabs(panel.panels.trailingTabs)
    }
}
