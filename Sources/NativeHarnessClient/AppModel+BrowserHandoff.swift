import Foundation
import YardletRemote

extension AppModel: BrowserHandoffPresenting {
    func handoffStarted(session: UUID, tabKey: UUID?, reason: String, notice: String, code: BrowserHandoffCode?) {
        let agentRun = sessionTools.run(session)
        let session = agentRun?.hostTaskID ?? session
        if let tabKey {
            let workspace = taskWorkspaces.state(for: session)
            if let agentRun, let client = workspace.browserClient,
               let tab = client.tab(key: tabKey, forSession: agentRun.id) { client.lend(tab, to: session) }
            offerBrowserTab(tabKey, under: session)
        }
        let title = store.sessions.first { $0.id == session }?.title ?? ""
        BrowserHandoffNotices.pending.insert(notice)
        browserHandoffWaits[session, default: []].append(BrowserHandoffWait(notice: notice, tabKey: tabKey, reason: reason,
                                                                            code: code))
        let shownReason = RemoteSummary.masked(reason)
        Task {
            guard (await systemNotificationCenter.authorization()).isDeliverable, await alertsOnThisComputer(),
                  BrowserHandoffNotices.pending.contains(notice) else { return }
            await systemNotificationCenter.post(SystemNotification(
                title: L10n.string("The agent needs you in the browser"),
                body: title.isEmpty ? shownReason : "\(title): \(shownReason)",
                identifier: notice, target: SystemNotificationTarget(sessionID: session, browserTab: tabKey)))
            if !BrowserHandoffNotices.pending.contains(notice) {
                systemNotificationCenter.removeNotifications(identifiers: [notice])
            }
        }
    }

    func handoffEnded(notice: String) {
        BrowserHandoffNotices.pending.remove(notice)
        systemNotificationCenter.removeNotifications(identifiers: [notice])
        for (session, waits) in browserHandoffWaits where waits.contains(where: { $0.notice == notice }) {
            let left = waits.filter { $0.notice != notice }
            browserHandoffWaits[session] = left.isEmpty ? nil : left
        }
        browserWaitSource?.takeBackSettledTabs()
    }

    func answerBrowserHandoff(_ notice: String, done: Bool, in session: UUID) -> Bool {
        answerBrowserWait(notice, in: session, handoff: done ? .done : .declined,
                          setupAsk: done ? .save(.suggested) : .declined)
    }

    func endBrowserWaitsForPersonsMessage(in session: UUID) {
        for wait in browserHandoffWaits[session] ?? [] where handoffTab(wait, in: session)?.lentBy == nil {
            answerBrowserWait(wait.notice, in: session, handoff: .personSentMessage, setupAsk: .personSentMessage)
        }
    }

    @discardableResult
    private func answerBrowserWait(_ notice: String, in session: UUID, handoff: BrowserHandoff.Answer,
                                   setupAsk: BrowserVaultSetupAsk.Answer) -> Bool {
        guard let wait = browserHandoffWaits[session]?.first(where: { $0.notice == notice }),
              let tab = handoffTab(wait, in: session) else { return false }
        if let ask = tab.vaultSetupAsk, ask.answer == nil, notice == BrowserAgentTools.handoffNotice(ask.id) {
            tab.answerSetupAsk(setupAsk)
            handoffEnded(notice: notice)
            return true
        }
        guard tab.handoff?.answer == nil else { return false }
        tab.answerHandoff(handoff)
        handoffEnded(notice: notice)
        return true
    }

    func handoffEndedAfterTurn(_ handoff: BrowserHandoff.ID, answer: BrowserHandoff.Answer, in tab: BrowserTab) {
        handoffEnded(notice: BrowserAgentTools.handoffNotice(handoff))
        let entered: String? = if case .codeEntered(let site) = answer { site } else { nil }
        guard answer == .done || answer == .declined || entered != nil, let session = tab.session,
              let task = store.sessions.first(where: { $0.id == session }), task.status == .ready,
              !followUps.queue(for: session).contains(where: { $0.state != .failed }) else { return }
        let scrub = { (text: String) in self.agentTools?.scrubBrowserText(text) ?? VaultSetupText.scrub(CredentialText.scrub(text)) }
        let notice: YardletSystemNotice
        if let entered {
            notice = .handoffCodeEntered(scrub(entered))
        } else if answer == .done {
            let address = tab.currentURL.flatMap { current -> String? in
                guard !current.isEmpty else { return nil }
                guard let client = browserWaitSource else { return current }
                return client.shownAddress(current)
            }
            notice = .handoffDone(address: address.map(scrub), title: scrub(tab.title))
        } else {
            notice = .browserHandoffDeclined
        }
        Task { _ = await deliverMessage(.systemNotice(notice), to: task) }
    }

    func endBrowserHandoffsAfterTurn(in session: UUID) {
        guard browserHandoffWaits[session] != nil else { return }
        let tabs = taskWorkspaces.state(for: session).browserClient?.tabs(forSession: session) ?? []
        for tab in tabs where tab.handoff?.outlivedTurn == true { tab.answerHandoff(.turnEnded) }
    }

    func browserHandoffSite(_ wait: BrowserHandoffWait, in session: UUID) -> String? {
        if let field = wait.code?.remoteField { return field.site }
        return handoffTab(wait, in: session).flatMap { URL(string: $0.lastPageURL ?? "")?.host() }
    }

    func fillHandoffCode(_ notice: String, tab: BrowserTab, code: String,
                         in session: UUID) async -> Result<String, BrowserHandoffCodeRefusal> {
        guard let code = RemoteOneTimeCode.normalized(code),
              let wait = browserHandoffWaits[session]?.first(where: { $0.notice == notice }),
              let binding = wait.code, binding.isLive(), tab.session == session, !tab.isClosed,
              wait.tabKey.map({ $0 == tab.key }) ?? true,
              let handoff = tab.handoff, handoff.answer == nil,
              notice == BrowserAgentTools.handoffNotice(handoff.id) else { return .failure(.ended) }
        guard !binding.claimed else { return .failure(.used) }
        setHandoffCodeClaimed(true, notice, in: session)
        func refuse(_ refusal: BrowserHandoffCodeRefusal) -> Result<String, BrowserHandoffCodeRefusal> {
            setHandoffCodeClaimed(false, notice, in: session)
            return .failure(refusal)
        }
        guard let frame = try? await VaultPageScripts.mainFrame(tab.devTools, timeout: .seconds(5)) else {
            return refuse(.ended)
        }
        guard BrowserHandoffCode.boundOrigin(frame.origin) == binding.origin else { return refuse(.siteChanged) }
        guard await VaultPageScripts.hasCodeField(tab.devTools, timeout: .seconds(5)) else { return refuse(.noCodeField) }
        guard binding.isLive(), !tab.isClosed, tab.session == session, tab.handoff?.id == handoff.id, tab.handoff?.answer == nil,
              browserHandoffWaits[session]?.contains(where: { $0.notice == notice }) == true else { return refuse(.ended) }
        agentTools?.noteVaultValues([code])
        guard await VaultPageScripts.fillCode(tab.devTools, frame: frame, fills: tab.vaultFills, code: code) else {
            return .failure(.notFilled)
        }
        if tab.handoff?.id == handoff.id { tab.answerHandoff(.codeEntered(site: binding.site)) }
        handoffEnded(notice: notice)
        return .success(binding.origin)
    }

    private func setHandoffCodeClaimed(_ claimed: Bool, _ notice: String, in session: UUID) {
        guard let index = browserHandoffWaits[session]?.firstIndex(where: { $0.notice == notice }) else { return }
        browserHandoffWaits[session]?[index].code?.claimed = claimed
    }

    private func handoffTab(_ wait: BrowserHandoffWait, in session: UUID) -> BrowserTab? {
        let tabs = taskWorkspaces.state(for: session).browserClient?.tabs(forSession: session) ?? []
        return tabs.first { $0.key == wait.tabKey } ?? (wait.tabKey == nil ? tabs.first { $0.handoff != nil } : nil)
    }

    func handoffWaitCeiling(for session: UUID) -> Duration {
        let harness = store.sessions.first { $0.id == session }?.harness ?? sessionTools.run(session)?.harness ?? .claudeCode
        return sessionToolWaitCeiling(for: harness)
    }
}

extension AppModel {
    func offerBrowserTab(_ tabKey: UUID, under session: UUID) {
        guard taskWorkspaces.panelWouldCoverTyping(session) else { return showBrowserTab(tabKey, under: session) }
        let workspace = taskWorkspaces.state(for: session)
        workspace.setPanels(TaskSurfaceNavigationProjection.addingTrailingTab(
            TaskSurfaceNavigationProjection.browserTabID(tabKey), in: workspace.panels))
    }

    func showBrowserTab(_ tabKey: UUID, under session: UUID) {
        let workspace = taskWorkspaces.state(for: session)
        workspace.setPanels(TaskSurfaceNavigationProjection.showing(
            TaskSurfaceNavigationProjection.browserTabID(tabKey), in: workspace.panels))
    }
}

struct BrowserHandoffWait: Equatable, Sendable {
    let notice: String
    let tabKey: UUID?
    let reason: String
    var code: BrowserHandoffCode?
}

@MainActor
enum BrowserHandoffNotices {
    static var pending: Set<String> = []
}
