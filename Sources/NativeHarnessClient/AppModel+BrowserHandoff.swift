import Foundation

/// A browser tab the agent hands to the person (`browser_handoff`, docs/AGENT_BROWSER_TOOLS.md, "Tools"): the task's side panel shows the
/// tab, with the agent's reason and Done and Decline in a bar above the page, and a notification tells the person; a
/// click opens the task with its panel on the tab. The notification goes when the handoff ends.
extension AppModel: BrowserHandoffPresenting {
    func handoffStarted(session: UUID, tabKey: UUID?, reason: String, notice: String) {
        if let tabKey {
            let workspace = taskWorkspaces.state(for: session)
            workspace.setPanels(TaskSurfaceNavigationProjection.showing(
                TaskSurfaceNavigationProjection.browserTabID(tabKey), in: workspace.panels))
        }
        let title = store.sessions.first { $0.id == session }?.title ?? ""
        BrowserHandoffNotices.pending.insert(notice)
        browserHandoffWaits[session, default: []].append(BrowserHandoffWait(notice: notice, tabKey: tabKey, reason: reason))
        Task {
            guard (await systemNotificationCenter.authorization()).isDeliverable,
                  BrowserHandoffNotices.pending.contains(notice) else { return }
            await systemNotificationCenter.post(SystemNotification(
                title: L10n.string("The agent needs you in the browser"),
                body: title.isEmpty ? reason : "\(title): \(reason)",
                identifier: notice, target: SystemNotificationTarget(sessionID: session, browserTab: tabKey)))
            // The handoff may have ended while the notification was on its way.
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
    }

    /// The person's answer to a handoff from elsewhere than the tab's bar (the phone remote): the bar's own answer, to
    /// the tab it is over, which ends the wait and its notification as the bar does. False when the tab is gone or
    /// already answered.
    func answerBrowserHandoff(_ notice: String, done: Bool, in session: UUID) -> Bool {
        // The agent's ask to keep a two-factor setup (docs/BROWSER_VAULT_DESIGN.md §20): I'm done saves it where the
        // panel's bar suggests, Decline is its Not Now.
        answerBrowserWait(notice, in: session, handoff: done ? .done : .declined,
                          setupAsk: done ? .save(.suggested) : .declined)
    }

    /// The person sent the task a message while its tabs wait on them (`answerWaits(_:forPersonsMessageIn:)`): each wait ends
    /// as that message, so the agent's call returns and the message reaches it, as the bar's Decline would end it.
    func endBrowserWaitsForPersonsMessage(in session: UUID) {
        for wait in browserHandoffWaits[session] ?? [] {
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

    /// A handoff that outlived the agent's turn ended (`BrowserHandoff.outlivedTurn`): its notification goes, and the
    /// person's Done or Decline goes to the task as a message, through the path another task's message takes, while the
    /// task is still idle with nothing of the person's waiting to go. Their own message, a new turn or the tab closing
    /// only ends it.
    func handoffEndedAfterTurn(_ handoff: BrowserHandoff.ID, answer: BrowserHandoff.Answer, in tab: BrowserTab) {
        handoffEnded(notice: BrowserAgentTools.handoffNotice(handoff))
        guard answer == .done || answer == .declined, let session = tab.session,
              let task = store.sessions.first(where: { $0.id == session }), task.status == .ready,
              !followUps.queue(for: session).contains(where: { $0.state != .failed }) else { return }
        let text: String
        if answer == .done {
            // As a tool's result names a page: a filled value in its address leaves only its site, and the vault's
            // values, keys and tokens, and a two-factor setup's secret go from the address and the title.
            let address = tab.currentURL.flatMap { current -> String? in
                guard !current.isEmpty else { return nil }
                guard let client = browserWaitSource else { return current }
                return client.shownAddress(current)
            }
            let title = tab.title.isEmpty || address == nil ? "" : " (“\(tab.title)”)"
            text = "The person pressed Done in the browser tab you handed them with browser_handoff after your turn "
                + "had ended. The page is at \(address ?? "an unknown address")\(title)."
        } else {
            text = "The person declined the browser_handoff you left after your turn ended. The tab is as they left it."
        }
        let scrubbed = agentTools?.scrubBrowserText(text) ?? VaultSetupText.scrub(CredentialText.scrub(text))
        Task { _ = await deliverMessage(to: task) { _ in scrubbed } }
    }

    /// The task's next turn started: what an earlier turn left with the person ends (`handoffEndedAfterTurn`).
    func endBrowserHandoffsAfterTurn(in session: UUID) {
        guard browserHandoffWaits[session] != nil else { return }
        let tabs = taskWorkspaces.state(for: session).browserClient?.tabs(forSession: session) ?? []
        for tab in tabs where tab.handoff?.outlivedTurn == true { tab.answerHandoff(.turnEnded) }
    }

    /// The site the handed-over tab shows, by its host.
    func browserHandoffSite(_ wait: BrowserHandoffWait, in session: UUID) -> String? {
        handoffTab(wait, in: session).flatMap { URL(string: $0.lastPageURL ?? "")?.host() }
    }

    private func handoffTab(_ wait: BrowserHandoffWait, in session: UUID) -> BrowserTab? {
        let tabs = taskWorkspaces.state(for: session).browserClient?.tabs(forSession: session) ?? []
        return tabs.first { $0.key == wait.tabKey } ?? (wait.tabKey == nil ? tabs.first { $0.handoff != nil } : nil)
    }

    func handoffWaitCeiling(for session: UUID) -> Duration {
        let harness = store.sessions.first { $0.id == session }?.harness ?? .claudeCode
        return sessionToolWaitCeiling(for: harness)
    }
}

extension AppModel {
    /// A task's panel shows its browser tab `tabKey`: a tab that waits on the person while the task's panel is not on
    /// screen, so the person finds its window or dialog when they come to the task, as `browser_handoff` leaves it;
    /// and a click on such a tab's notification. The task in front stays.
    func showBrowserTab(_ tabKey: UUID, under session: UUID) {
        let workspace = taskWorkspaces.state(for: session)
        workspace.setPanels(TaskSurfaceNavigationProjection.showing(
            TaskSurfaceNavigationProjection.browserTabID(tabKey), in: workspace.panels))
    }
}

/// A tab the agent handed to the person and waits on: its notification's name, the tab, and the agent's reason.
struct BrowserHandoffWait: Equatable, Sendable {
    let notice: String
    let tabKey: UUID?
    let reason: String
}

/// The handoffs whose notification may still be shown.
@MainActor
enum BrowserHandoffNotices {
    static var pending: Set<String> = []
}
