import Foundation
import YardletRemote

extension RemoteTabViewportMode {
    var title: String {
        switch self {
        case .auto: L10n.string("Auto Fit")
        case .mobile: L10n.string("Mobile")
        case .desktop: L10n.string("Desktop")
        }
    }
}

extension RemoteTabViewportNote {
    var words: String { "\(width) × \(height) · " + (mobile ? L10n.string("Mobile") : L10n.string("Desktop")) }
}

extension RemoteBrowserModel {
    private static let surfacePrefix = "browser:"

    static func isSurface(_ id: String) -> Bool { id.hasPrefix(surfacePrefix) }

    func surfaceTabs(for taskID: String) -> [WorkSurfaceTab] {
        tabs(for: taskID).map { tab in
            WorkSurfaceTab(id: Self.surfacePrefix + tab.tabId,
                           title: BrowserTabTitle.make(pageTitle: tab.title ?? "", address: tab.url),
                           systemName: "globe", isClosable: canControlTabs,
                           isLoading: tab.loading == true || isAskedToLoad(tab),
                           waitNote: tab.waiting == RemoteProtocol.printWait ? printWords(hostName)
                               : tab.waiting.flatMap(BrowserPersonWait.Kind.init(rawValue:)).map { Self.waitWords($0, on: tab) })
        }
    }

    func watchedSurface(in taskID: String) -> String? {
        self.taskID == taskID ? tabID.map { Self.surfacePrefix + $0 } : nil
    }

    func panels(_ panels: TaskSurfaceNavigationProjection.PanelState, holdingTabsOf taskID: String)
        -> TaskSurfaceNavigationProjection.PanelState {
        let tabs = tabs(for: taskID), listed = tabs.map { Self.surfacePrefix + $0.tabId }
        let gone = panels.trailingTabs.filter { Self.isSurface($0) && !listed.contains($0) }
        var next = gone.isEmpty ? panels : TaskSurfaceNavigationProjection.closingTrailingTabs(gone, in: panels)
        let front = tabs.first { $0.active == true }.map { Self.surfacePrefix + $0.tabId }
        for id in (front.map { [$0] } ?? []) + listed.filter({ $0 != front }) {
            guard let key = TaskSurfaceNavigationProjection.browserKey(inTab: id) else { continue }
            next = TaskSurfaceNavigationProjection.addingBrowserTab(key, after: nil, in: next)
        }
        if next.trailingSurfaceID == TaskSurfaceNavigationProjection.launcherID, !panels.trailingTabs.contains(where: Self.isSurface),
           let page = TaskSurfaceNavigationProjection.latestBrowserTab(in: next) {
            next = TaskSurfaceNavigationProjection.showing(page, in: next)
        }
        return next
    }

    func selectSurfaceTab(_ id: String, taskID: String) {
        guard Self.isSurface(id) else { return }
        let tabID = String(id.dropFirst(Self.surfacePrefix.count))
        if self.taskID == taskID { select(tabID) }
        else { show(taskID: taskID, tabID: tabID) }
    }

    func closeSurfaceTab(_ id: String, taskID: String) {
        closeSurfaceTabs([id], taskID: taskID)
    }

    func closeSurfaceTabs(_ ids: [String], taskID: String, refused: (@MainActor (String) -> Void)? = nil) {
        closeTabs(ids.filter(Self.isSurface).map { String($0.dropFirst(Self.surfacePrefix.count)) }, in: taskID, refused: refused)
    }

    func newSurfaceTab(taskID: String) {
        if self.taskID != taskID { show(taskID: taskID) }
        openAddress("about:blank", inNewTab: true)
    }

    enum Cover: Equatable {
        case none, loading, late, away, unlisted, noTabs, outsideFile
    }

    func cover(isConnected: Bool, isShortlyAway: Bool = false, hasPicture: Bool) -> Cover {
        let isAway = !isConnected && !isShortlyAway
        if tabs.isEmpty {
            if isAway { return .away }
            if isUnlisted, isConnected { return .unlisted }
            if isListed { return .noTabs }
        }
        if watchedTab?.url == "file://" { return .outsideFile }
        if hasPicture { return .none }
        if isAway { return .away }
        return isPictureLate && watchedTab?.waiting == nil ? .late : .loading
    }

    func waitNotice(host: String) -> String? {
        if watchedTab?.waiting == RemoteProtocol.printWait { return printWords(host) }
        guard let tab = watchedTab, tab.requestId == nil,
              let waiting = tab.waiting.flatMap(BrowserPersonWait.Kind.init(rawValue:)),
              waiting != .permission || !answersPermissions || tab.permission == nil else { return nil }
        return L10n.format("%@. Answer it on %@.", Self.waitWords(waiting, on: tab), host)
    }

    private func printWords(_ host: String) -> String {
        L10n.format("A print dialog is open on %@.", host)
    }

    private static func waitWords(_ kind: BrowserPersonWait.Kind, on tab: RemoteBrowserTab) -> String {
        BrowserPersonWaitText.describe(BrowserPersonWait(kind: kind, id: ""),
                                       site: tab.url.flatMap { URL(string: $0)?.host() })
    }
}
