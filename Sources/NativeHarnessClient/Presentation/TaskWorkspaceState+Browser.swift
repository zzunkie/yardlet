import Foundation

@MainActor
final class BrowserPanelLink {
    let client: BrowserHostClient
    let session: UUID
    fileprivate var observer: UUID?
    fileprivate var knownOpen: Set<UUID> = []
    fileprivate var pauses = 0
    fileprivate var closing: Set<UUID> = []

    init(client: BrowserHostClient, session: UUID) {
        self.client = client
        self.session = session
    }
}

extension TaskWorkspaceState {
    private typealias Navigation = TaskSurfaceNavigationProjection

    func attachBrowser(_ client: BrowserHostClient, session: UUID) {
        guard browserLink == nil else { return }
        let link = BrowserPanelLink(client: client, session: session)
        browserLink = link
        link.observer = client.addTabsObserver(forSession: session) { [weak self] in self?.syncBrowserTabs() }
        let allKeys = Navigation.browserKeys(in: panels)
        let blanks = allKeys.filter { key in browserTabs.tab(key)?.address.isEmpty ?? true }
        if !blanks.isEmpty {
            setPanels(Navigation.closingTrailingTabs(blanks.map(Navigation.browserTabID), in: panels))
            browserTabs.remove(blanks)
        }
        rememberSavedBrowserTabs()
        syncBrowserTabs()
    }

    func detachBrowser() {
        guard let link = browserLink else { return }
        if let observer = link.observer { link.client.removeTabsObserver(observer, forSession: link.session) }
        browserLink = nil
        isBrowserPoppedOut = false
    }

    func rememberSavedBrowserTabs() {
        guard let link = browserLink, link.client.tabs(forSession: link.session).isEmpty,
              link.client.rememberedTabs(forSession: link.session) == nil else { return }
        let allKeys = Navigation.browserKeys(in: panels)
        let saved = allKeys.compactMap { key -> (key: UUID, tab: TaskBrowserTabs.Tab)? in
            guard let tab = browserTabs.tab(key), !tab.address.isEmpty else { return nil }
            return (key, tab)
        }
        guard !saved.isEmpty else { return }
        let latest = Navigation.browserKey(inTab: Navigation.latestBrowserTab(in: panels))
        link.client.rememberTabs(BrowserRememberedTabs(addresses: saved.map { $0.tab.address }, keys: saved.map { $0.key },
                                                       titles: saved.map { $0.tab.title }, favicons: saved.map { $0.tab.favicon },
                                                       fronted: saved.firstIndex { $0.key == latest } ?? 0),
                                 forSession: link.session)
    }

    func syncBrowserTabs() {
        guard let link = browserLink, link.pauses == 0 else { return }
        let client = link.client
        let open = client.tabs(forSession: link.session)
        var next = panels
        var previous: UUID?
        let agentTab = client.agentUsedTab(forSession: link.session)
        for tab in open {
            next = Navigation.addingBrowserTab(tab.key, after: previous, in: next)
            previous = tab.key
            browserTabs.update(tab.key, address: tab.lastPageURL, title: tab.title, favicon: tab.favicon,
                               isLoading: tab.isLoading, isDiscarded: tab.isDiscarded)
            browserTabs.mark(tab.key, wait: client.personWait(of: tab), site: tab.currentURL.flatMap { URL(string: $0)?.host() },
                             isAgentUsing: tab === agentTab, audio: tab.audio, isMuted: tab.isMuted)
        }
        let openKeys = Set(open.map(\.key))
        if client.isHostRunning {
            let lostWithHost = Set(client.rememberedTabs(forSession: link.session)?.keys ?? [])
            let closed = link.knownOpen.subtracting(openKeys).subtracting(lostWithHost)
            if !closed.isEmpty {
                let shownClosed = Navigation.browserKey(inTab: next.trailingSurfaceID).map(closed.contains) ?? false
                let closedByPerson = !closed.isDisjoint(with: link.closing)
                next = Navigation.closingTrailingTabs(closed.map(Navigation.browserTabID), in: next)
                browserTabs.remove(closed)
                if shownClosed, closedByPerson {
                    showInEngine(Navigation.browserKey(inTab: next.trailingSurfaceID), link: link)
                } else if shownClosed, let fronted = client.tab(forSession: link.session),
                   next.trailingTabs.contains(Navigation.browserTabID(fronted.key)) {
                    next = Navigation.showing(Navigation.browserTabID(fronted.key), in: next)
                }
            }
            link.knownOpen = openKeys
            link.closing = link.closing.filter { key in open.contains { $0.key == key && $0.isClosing } }
            let shown = Navigation.browserKey(inTab: next.trailingSurfaceID)
            if let asking = open.first(where: { $0.closeQuestion != nil }),
               open.first(where: { $0.key == shown })?.closeQuestion == nil {
                next = Navigation.showing(Navigation.browserTabID(asking.key), in: next)
                showInEngine(asking.key, link: link)
            }
        } else {
            link.knownOpen = []
            if !link.closing.isEmpty {
                next = Navigation.closingTrailingTabs(link.closing.map(Navigation.browserTabID), in: next)
                browserTabs.remove(link.closing)
                link.closing = []
            }
        }
        if let fronted = client.tab(forSession: link.session) {
            let shown = Navigation.browserKey(inTab: next.trailingSurfaceID)
            if shown.map(openKeys.contains) ?? true {
                next = Navigation.frontingBrowserTab(fronted.key, in: next)
            }
        }
        setPanels(next)
    }

    private func showInEngine(_ key: UUID?, link: BrowserPanelLink) {
        guard let key, let tab = link.client.tab(key: key, forSession: link.session) else { return }
        link.pauses += 1
        link.client.show(tab)
        link.pauses -= 1
    }

    func frontShownBrowserTab() {
        guard let link = browserLink, let key = Navigation.browserKey(inTab: panels.trailingSurfaceID),
              let tab = link.client.tab(key: key, forSession: link.session) else { return }
        link.client.show(tab)
    }

    @discardableResult
    func openBrowserTab(after: String? = nil, address: String? = nil) -> UUID? {
        guard Navigation.browserKeys(in: panels).count < BrowserHostClient.maxTabsPerSession else { return nil }
        let key = UUID()
        if let address { browserTabs.setAddress(address, for: key) }
        setPanels(Navigation.showingNewBrowserTab(key, after: after, in: panels))
        return key
    }

    @discardableResult
    func openBrowserPage(_ url: URL) -> Bool {
        guard let key = openBrowserTab(address: url.absoluteString) else { return false }
        if browserClient == nil { browserTabs.preview(for: key).navigate() }
        return true
    }

    @discardableResult
    func showServer(_ server: TaskServerPort) -> Bool {
        let shown = Navigation.browserKeys(in: panels).first {
            Self.address(browserTabAddress($0), isLocalhostPort: server.port)
        }
        guard let shown else { return openBrowserPage(server.url) }
        setPanels(Navigation.showing(Navigation.browserTabID(shown), in: panels))
        return true
    }

    static func address(_ address: String?, isLocalhostPort port: Int) -> Bool {
        guard let address, let components = URLComponents(string: address),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = components.host?.lowercased(),
              ["localhost", "127.0.0.1", "::1", "[::1]", "0.0.0.0"].contains(host) else { return false }
        return (components.port ?? (scheme == "https" ? 443 : 80)) == port
    }

    @discardableResult
    func openBrowserEngineTab(_ key: UUID, viewport: BrowserViewport) throws -> BrowserTab? {
        guard let link = browserLink else { return nil }
        let client = link.client
        link.pauses += 1
        defer {
            link.pauses -= 1
            frontShownBrowserTab()
            syncBrowserTabs()
        }
        if let tab = client.tab(key: key, forSession: link.session) { return tab }
        if client.tabs(forSession: link.session).isEmpty {
            rememberSavedBrowserTabs()
            if client.rememberedTabs(forSession: link.session) != nil {
                try client.restoreTabs(forSession: link.session, viewport: viewport, fronting: key)
            }
            if let tab = client.tab(key: key, forSession: link.session) {
                client.show(tab)
                return tab
            }
        }
        let keys = Navigation.browserKeys(in: panels)
        let before = keys.firstIndex(of: key).map { keys[..<$0] } ?? []
        let after = before.reversed().lazy.compactMap { client.tab(key: $0, forSession: link.session) }.first
        let address = browserTabs.tab(key)?.address ?? ""
        return try client.newTab(forSession: link.session, url: address.isEmpty ? "about:blank" : address,
                                 viewport: viewport, select: true, key: key, after: after)
    }

    func closeSidePanelTabs(_ ids: [String]) {
        let keys = ids.compactMap { Navigation.browserKey(inTab: $0) }
        guard let link = browserLink, !keys.isEmpty else {
            setPanels(Navigation.closingTrailingTabs(ids, in: panels))
            browserTabs.remove(keys)
            return
        }
        let asking = keys.compactMap { link.client.tab(key: $0, forSession: link.session) }
        let askingKeys = Set(asking.map(\.key))
        link.pauses += 1
        setPanels(Navigation.closingTrailingTabs(ids.filter { Navigation.browserKey(inTab: $0).map { !askingKeys.contains($0) } ?? true },
                                                  in: panels))
        browserTabs.remove(keys.filter { !askingKeys.contains($0) })
        link.closing.formUnion(askingKeys)
        for tab in asking { link.client.requestClose(tab) }
        frontShownBrowserTab()
        link.pauses -= 1
        syncBrowserTabs()
    }

    func reloadBrowserTab(_ key: UUID) {
        guard let link = browserLink, let tab = link.client.tab(key: key, forSession: link.session) else { return }
        tab.send(.navigation(tab: tab.id, action: .reload))
    }

    @discardableResult
    func duplicateBrowserTab(_ key: UUID) -> UUID? {
        let open = browserLink.flatMap { $0.client.tab(key: key, forSession: $0.session) }
        let address = open?.lastPageURL ?? browserTabs.tab(key)?.address ?? ""
        return openBrowserTab(after: Navigation.browserTabID(key), address: address.isEmpty ? nil : address)
    }

    func setBrowserTabMuted(_ key: UUID, _ muted: Bool) {
        guard let link = browserLink, let tab = link.client.tab(key: key, forSession: link.session) else { return }
        tab.setMuted(muted)
    }

    func browserTabAddress(_ key: UUID) -> String? {
        browserLink.flatMap { $0.client.tab(key: key, forSession: $0.session)?.currentURL } ?? browserTabs.tab(key)?.address
    }

    func isBrowserTabOpen(_ key: UUID) -> Bool {
        browserLink.map { $0.client.tab(key: key, forSession: $0.session) != nil } ?? false
    }

    func reopenClosedBrowserTab(viewport: BrowserViewport) throws {
        guard let link = browserLink else { return }
        _ = try link.client.reopenClosedTab(forSession: link.session, viewport: viewport)
    }
}
