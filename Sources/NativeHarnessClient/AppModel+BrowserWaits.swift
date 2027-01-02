import Foundation

struct BrowserTaskWait: Equatable, Sendable {
    var wait: BrowserPersonWait
    var tabKey: UUID
    var site: String?
}

extension AppModel {
    func followBrowserWaits(of client: BrowserHostClient) {
        browserWaitSource = client
        client.onPersonWaitsChange = { [weak self] in self?.refreshBrowserWaits() }
        client.onHandoffEndedAfterTurn = { [weak self] tab, handoff, answer in
            self?.handoffEndedAfterTurn(handoff, answer: answer, in: tab)
        }
        client.onDownload = { [weak self] tab, download in self?.noteBrowserDownload(download, in: tab) }
        refreshBrowserWaits()
    }

    func noteBrowserDownload(_ download: BrowserDownload, in tab: BrowserTab) {
        let session = tab.session
        let source = download.url.flatMap { $0.isEmpty ? nil : $0 } ?? tab.agentDownloadAddress
        agentDownloadChecks.note(
            download, key: "\(tab.id)-\(download.id)",
            isAgents: session != nil && tab.downloadsAreAgents && agentTools != nil,
            ask: { [weak self] in
                guard let session, let agentTools = self?.agentTools else { return true }
                return await agentTools.allowsAgentDownload(from: source, fileName: download.fileName, sessionID: session)
            },
            cancel: { [weak tab] in tab?.send(.cancelDownload(tab: tab?.id ?? 0, download: download.id)) },
            trash: { path in
                Task.detached(priority: .userInitiated) { try? Trash.move(URL(filePath: path)) }
            })
    }

    func refreshBrowserWaits() {
        guard let client = browserWaitSource else { return }
        lendWaitingTabsOfSubagents(in: client)
        client.takeBackSettledTabs()
        var next: [UUID: BrowserTaskWait] = [:]
        for session in client.sessionsWithTabs where session != TaskWorkspaceStore.mailID && sessionTools.run(session) == nil {
            let waits = client.tabs(forSession: session).compactMap { tab -> (BrowserTab, BrowserPersonWait)? in
                guard let wait = client.personWait(of: tab),
                      !(wait.agentLed && (tab.lentBy != nil || isInTurn(session))) else { return nil }
                return (tab, wait)
            }
            guard let best = waits.min(by: { Self.order($0.1.kind) < Self.order($1.1.kind) }) else { continue }
            let (tab, wait) = best
            next[session] = BrowserTaskWait(wait: wait, tabKey: tab.key, site: tab.currentURL.flatMap { URL(string: $0)?.host() })
        }
        let previous = browserWaits
        guard next != previous else { return }
        browserWaits = next
        for session in Set(previous.keys).union(next.keys) where previous[session] != next[session] {
            refreshAttentionDetail(for: session)
            if let ended = previous[session], ended.wait.kind != .handoff, next[session]?.wait != ended.wait {
                systemNotificationCenter.removeNotifications(identifiers: [Self.notice(ended)])
            }
            guard let wait = next[session], previous[session]?.wait != wait.wait,
                  let tab = client.tab(key: wait.tabKey, forSession: session) else { continue }
            if !client.tabs(forSession: session).contains(where: { $0.visiblePanelCount > 0 }) {
                offerBrowserTab(wait.tabKey, under: session)
            }
            let seen = tab.visiblePanelCount > 0 && applicationAttention?.isActive == true
            if wait.wait.kind != .handoff, !seen { announce(wait, in: session) }
        }
    }

    func takeBackBrowserTabs(of run: AgentRun) {
        guard let client = browserWaitSource else { return }
        client.takeBackTabs(of: run.id)
        refreshBrowserWaits()
    }

    private func lendWaitingTabsOfSubagents(in client: BrowserHostClient) {
        for session in client.sessionsWithTabs {
            guard let run = sessionTools.run(session), !run.state.isFinished, store.sessions.contains(where: { $0.id == run.hostTaskID })
            else { continue }
            for tab in client.tabs(forSession: session) {
                guard let wait = client.personWait(of: tab), !wait.agentLed else { continue }
                _ = taskWorkspaces.state(for: run.hostTaskID)
                client.lend(tab, to: run.hostTaskID)
            }
        }
    }

    private static func order(_ kind: BrowserPersonWait.Kind) -> Int {
        switch kind {
        case .handoff: 0
        case .passkey: 1
        case .signIn: 2
        case .permission: 3
        case .externalApp: 4
        case .javaScriptDialog: 5
        case .fileChooser: 6
        }
    }

    static func notice(_ wait: BrowserTaskWait) -> String {
        "yardlet-browser-wait-\(wait.tabKey.uuidString)-\(wait.wait.id)"
    }

    private func announce(_ wait: BrowserTaskWait, in session: UUID) {
        let title = store.sessions.first { $0.id == session }?.title ?? ""
        let what = BrowserPersonWaitText.describe(wait.wait, site: wait.site)
        let notice = Self.notice(wait)
#if DEBUG
        browserWaitAnnouncements.append(notice)
#endif
        Task {
            guard (await systemNotificationCenter.authorization()).isDeliverable, await alertsOnThisComputer(),
                  browserWaits[session] == wait else { return }
            await systemNotificationCenter.post(SystemNotification(
                title: L10n.string("Waiting for you in the browser"),
                body: title.isEmpty ? what : "\(title): \(what)",
                identifier: notice, target: SystemNotificationTarget(sessionID: session, browserTab: wait.tabKey)))
            if browserWaits[session] != wait { systemNotificationCenter.removeNotifications(identifiers: [notice]) }
        }
    }
}

@MainActor
final class AgentDownloadChecks {
    private enum Check {
        case asking(BrowserDownload)
        case declined
    }

    private var checks: [String: Check] = [:]

    func note(_ download: BrowserDownload, key: String, isAgents: Bool, ask: @escaping @MainActor () async -> Bool,
              cancel: @escaping @MainActor () -> Void, trash: @escaping @MainActor (String) -> Void) {
        switch checks[key] {
        case .asking?:
            checks[key] = .asking(download)
            return
        case .declined?:
            if download.state != .started, download.state != .inProgress { end(download, key: key, trash: trash) }
            return
        case nil:
            break
        }
        guard download.state == .started, isAgents else { return }
        checks[key] = .asking(download)
        Task { @MainActor [weak self] in
            let allowed = await ask()
            guard let self, case let .asking(latest)? = self.checks[key] else { return }
            guard !allowed else {
                self.checks[key] = nil
                return
            }
            self.checks[key] = .declined
            if latest.state == .started || latest.state == .inProgress {
                cancel()
            } else {
                self.end(latest, key: key, trash: trash)
            }
        }
    }

    func isChecking(_ key: String) -> Bool { checks[key] != nil }

    private func end(_ download: BrowserDownload, key: String, trash: (String) -> Void) {
        checks[key] = nil
        if download.state == .completed, !download.path.isEmpty { trash(download.path) }
    }
}
