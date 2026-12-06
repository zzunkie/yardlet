import Foundation

extension AppModel {
    func openExternalLinks(_ urls: [URL], elsewhere: @escaping @MainActor (URL) -> Void) {
        guard !isRestoringIndex else {
            pendingExternalLinks.append((urls, elsewhere))
            return
        }
        for url in urls { openExternalLink(url, elsewhere: elsewhere) }
    }

    func handlePendingExternalLinks() {
        let pending = pendingExternalLinks
        pendingExternalLinks = []
        for (urls, elsewhere) in pending { openExternalLinks(urls, elsewhere: elsewhere) }
    }

    private func openExternalLink(_ url: URL, elsewhere: @MainActor (URL) -> Void) {
        if let task = splits.focusedSessionID, store.sessions.contains(where: { $0.id == task }),
           taskWorkspaces.state(for: task).openBrowserPage(url) {
            taskSurfaceRevealRequest += 1
            return
        }
        guard taskWorkspaces.draft.openBrowserPage(url) else { return elsewhere(url) }
        if splits.selection != .home { splits.newTab() }
        taskSurfaceRevealRequest += 1
    }

    func openMailLink(_ url: URL, elsewhere: (URL) -> Void) {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), taskWorkspaces.mail.openBrowserPage(url)
        else { return elsewhere(url) }
    }

    func closeMailBrowser() {
        guard taskWorkspaces.loadedState(for: TaskWorkspaceStore.mailID) != nil else { return }
        taskWorkspaces.remove(for: TaskWorkspaceStore.mailID)
    }
}
