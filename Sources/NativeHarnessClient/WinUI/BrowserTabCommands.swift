import Foundation

@MainActor
enum BrowserTabCommands {
    static func perform(_ action: SidePanelStrip.PageAction, on key: UUID, in workspace: TaskWorkspaceState,
                        tells: @MainActor (Bool) -> Void = ConversationStyle.tellCopied) -> Bool {
        switch action {
        case .newToTheRight:
            return workspace.openBrowserTab(after: TaskSurfaceNavigationProjection.browserTabID(key)) != nil
        case .duplicate:
            return workspace.duplicateBrowserTab(key) != nil
        case .reload:
            workspace.reloadBrowserTab(key)
        case .copyAddress:
            if let address = BrowserTabAddress.copiable(workspace.browserTabAddress(key)) {
                tells(ConversationStyle.copy(address, tells: false))
            }
        case .openOutside:
            openOutside(key, in: workspace)
        case let .mute(isMuted):
            workspace.setBrowserTabMuted(key, isMuted)
        }
        return true
    }

    static func openOutside(_ key: UUID?, in workspace: TaskWorkspaceState) {
        guard let url = BrowserTabAddress.external(key.flatMap(workspace.browserTabAddress)) else { return }
        WindowsBrowser.openLink(url)
    }

    static func item(_ id: String, isShown: Bool, in workspace: TaskWorkspaceState) -> SidePanelStrip.Item? {
        guard let key = TaskSurfaceNavigationProjection.browserKey(inTab: id) else { return nil }
        return SidePanelStrip.Item(tab: TaskSidePanelTabs.browserTab(key, in: workspace.browserTabs), isShown: isShown,
                                   page: .init(key: key, address: workspace.browserTabs.tab(key)?.address,
                                               isOpen: workspace.isBrowserTabOpen(key)))
    }
}
