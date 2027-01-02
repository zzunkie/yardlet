import Foundation
import Observation
import YardletRemote

extension AppModel {
    enum NotificationOpenOutcome: Equatable {
        case opened
        case archived
        case missing
    }

    func handleNotificationResponse(_ response: SystemNotificationResponse) async {
        if let reveal = response.target.personalAgent { return revealPersonalAgent(reveal) }
        if let thread = response.target.mailThread { return revealMailThread(thread) }
        if let remote = response.target.remoteTask {
            if response.action == .allowOnce, let requestID = response.target.requestID,
               await allowRemoteOnce?(remote.hostID, remote.taskID, requestID) == true {
                withdrawRemoteTaskNotification(hostID: remote.hostID, taskID: remote.taskID)
                return
            }
            withdrawRemoteTaskNotification(hostID: remote.hostID, taskID: remote.taskID)
            if remoteHosts?.opensAlone(remote.hostID) != true { applicationAttention?.bringForward() }
            return openRemoteTask?(remote.hostID, remote.taskID) ?? ()
        }
        if response.target.opensRemoteSettings {
            applicationAttention?.bringForward()
            return remoteControl?.openSettings?() ?? ()
        }
        guard !isRestoringIndex else {
            pendingNotificationResponses.append(response)
            return
        }
        if response.action == .allowOnce, await allowOnce(response.target) { return }
        if await openTask(from: response.target) == .missing { applicationAttention?.tellTaskIsGone() }
    }

    func handlePendingNotificationResponses() {
        let responses = pendingNotificationResponses
        pendingNotificationResponses = []
        guard !responses.isEmpty else { return }
        Task {
            for response in responses { await handleNotificationResponse(response) }
        }
    }

    @discardableResult
    func openTask(from target: SystemNotificationTarget) async -> NotificationOpenOutcome {
        if let sessionID = target.sessionID { splitWindows.useWindow(showing: sessionID) }
        applicationAttention?.bringForward()
        guard let sessionID = target.sessionID else { return .missing }
        if store.sessions.contains(where: { $0.id == sessionID }) {
            revealTask(sessionID)
            if let tab = target.browserTab { showBrowserTab(tab, under: sessionID) }
            if target.simulator { showHandedOverSimulator(of: sessionID) }
            return .opened
        }
        if store.archivedSessions == nil { try? await store.loadArchivedSessions() }
        guard store.archivedSessions?.contains(where: { $0.id == sessionID }) == true else {
            return .missing
        }
        archivedTasksRevealRequest += 1
        return .archived
    }

    @discardableResult
    func allowOnce(_ target: SystemNotificationTarget) async -> Bool {
        guard let requestID = target.requestID,
              let session = store.sessions.first(where: { $0.id == target.sessionID }),
              let route = pendingApproval(requestID, in: session)?.allowOnce else { return false }
        if session.status == .waitingForApproval {
            guard isAttached(session.id) || isHeldBySessionTools(requestID, in: session.id) else { return false }
            await store.markRead(id: session.id)
        } else {
            guard isHeldBySessionTools(requestID, in: session.id) else { return false }
        }
        return await answer(requestID, with: route, in: session)
    }

    func answerOldestApproval(in sessionID: UUID, allowing: Bool) -> Bool {
        guard let session = store.sessions.first(where: { $0.id == sessionID }),
              let oldest = pendingApprovals(in: session).first,
              isAttached(session.id) || isHeldBySessionTools(oldest.id, in: session.id),
              let route = allowing ? oldest.allowOnce : oldest.deny else { return false }
        Task { await answer(oldest.id, with: route, in: session) }
        return true
    }

    func homeApproval(in session: SessionRecord) -> NotificationApprovalProjection.PendingRequest? {
        guard let newest = newestPendingApproval(in: session), newest.allowOnce != nil, newest.deny != nil,
              isAttached(session.id) || isHeldBySessionTools(newest.id, in: session.id) else { return nil }
        return newest
    }

    func answerHomeApproval(in session: SessionRecord, allowing: Bool) {
        guard let request = homeApproval(in: session), let route = allowing ? request.allowOnce : request.deny else { return }
        Task {
            await store.markRead(id: session.id)
            _ = await answer(request.id, with: route, in: session)
        }
    }

    private func isHeldBySessionTools(_ requestID: String, in sessionID: UUID) -> Bool {
        sessionToolRequests(in: sessionID).contains { $0.id == requestID }
    }

    func waitsForPersonsMessage(_ text: String, in sessionID: UUID) -> [NotificationApprovalProjection.PendingRequest]? {
        guard let session = store.sessions.first(where: { $0.id == sessionID }), isRunning(sessionID), isAttached(sessionID),
              composerDrafts.tasks.existingDraft(for: sessionID)?.editState == nil,
              !isHeld(session, by: TaskBlocker.holdingOffActions), sendRefusal(for: session) == nil else { return nil }
        let command = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch session.harness {
        case .codex where CodexComposerCommands.isBuiltin(command): return nil
        case .claudeCode where ClaudeComposerCommands.isResetCandidate(command): return nil
        default: break
        }
        let requests = conversationRequests(in: session).filter(isDeclinedByMessage)
        return requests.isEmpty && browserHandoffWaits[sessionID]?.isEmpty != false
            && simulatorTools.handoffs.waiting(for: sessionID) == nil ? nil : requests
    }

    func approvalWaitSend(for session: SessionRecord) -> ApprovalWaitSend? {
        guard isRunning(session.id), isAttached(session.id),
              let policy = FollowUpPolicy(harness: session.harness) else { return nil }
        return ApprovalWaitSend(policy: policy, declinedByMessage: conversationRequests(in: session).map(isDeclinedByMessage))
    }

    private func conversationRequests(in session: SessionRecord) -> [NotificationApprovalProjection.PendingRequest] {
        let subagents = Set(sessionTools.runs(hostedBy: session.id).flatMap(\.pendingRequests).map(\.id))
        let codex = codexPresentationBySessionID[session.id]
        return pendingApprovals(in: session).filter {
            !subagents.contains($0.id) && !NotificationApprovalProjection.isRaisedBySubagent($0.id, codex: codex)
        }
    }

    func isDeclinedByMessage(_ request: NotificationApprovalProjection.PendingRequest) -> Bool {
        request.declinedByMessage != nil || sessionTools.isBoundForm(request.id)
    }

    @discardableResult
    func answerWaits(_ requests: [NotificationApprovalProjection.PendingRequest], forPersonsMessageIn sessionID: UUID) async
        -> Bool {
        endBrowserWaitsForPersonsMessage(in: sessionID)
        simulatorTools.handoffs.answer(.personSentMessage, for: sessionID)
        var answered = false
        for request in requests {
            guard let current = store.sessions.first(where: { $0.id == sessionID }),
                  pendingApproval(request.id, in: current) != nil else { continue }
            if sessionTools.dismissBoundForm(request.id) {
                answered = true
                continue
            }
            guard let route = request.declinedByMessage else { continue }
            if route.isPlainDenial, readsDenialNote(request.id, in: current) {
                await respond(to: request.id, answer: .denial(reason: PersonsMessageAnswer.denial), in: current)
                answered = true
            } else {
                answered = await answer(request.id, with: route, in: current) || answered
            }
        }
        return answered
    }

    func readsDenialNote(_ requestID: String, in session: SessionRecord) -> Bool {
        guard heldRequests(in: session.id).contains(where: { $0.id == requestID }) else {
            return session.harness == .claudeCode
        }
        let run = sessionTools.runs(hostedBy: session.id).first { $0.pendingRequests.contains { $0.id == requestID } }
        return run?.adapter is any HarnessStructuredPermissionResponding
    }

    private func answer(_ requestID: String, with route: ConversationRequestRoute, in session: SessionRecord) async -> Bool {
        switch route {
        case let .decision(decision):
            await respond(to: requestID, decision: decision, in: session)
        case let .providerAction(action):
            await respond(to: requestID, action: action, in: session)
        case let .codex(response):
            await respondCodex(to: requestID, response: response, in: session)
        case .answer, .structured:
            return false
        }
        return true
    }

    func announcesCompletion(of session: SessionRecord) -> Bool {
        if !followUps.isPaused(session.id), followUps.queue(for: session.id).contains(where: { $0.state != .failed }) {
            return false
        }
        if TurnCompletionAnnouncement.leavesBackgroundAgentRunning(transcriptBySessionID[session.id] ?? []) {
            return false
        }
        return TurnCompletionAnnouncement.answersPerson(conversationTurns(of: session))
    }

    func pendingApprovals(in session: SessionRecord) -> [NotificationApprovalProjection.PendingRequest] {
        NotificationApprovalProjection.pendingRequests(
            harness: session.harness,
            transcript: transcriptBySessionID[session.id] ?? [],
            codex: codexPresentationBySessionID[session.id]
        )
        + heldRequests(in: session.id).map {
            NotificationApprovalProjection.pendingRequest(for: $0)
                ?? NotificationApprovalProjection.PendingRequest(
                    id: $0.id, allowOnce: nil, declinedByMessage: NotificationApprovalProjection.messageDecline(for: $0))
        }
    }

    func pendingApproval(_ requestID: String, in session: SessionRecord) -> NotificationApprovalProjection.PendingRequest? {
        pendingApprovals(in: session).first { $0.id == requestID }
    }

    func newestPendingApproval(in session: SessionRecord) -> NotificationApprovalProjection.PendingRequest? {
        let pending = pendingApprovals(in: session)
        if let newest = sessionTools.newestRequest(among: pending.map(\.id), in: session.id) {
            return pending.last { $0.id == newest }
        }
        guard session.harness == .codex else { return nil }
        let transcriptRequest = (transcriptBySessionID[session.id] ?? []).last { entry in
            if case .permission(_, .pending) = entry.content { true } else { false }
        }
        guard case let .permission(request, _)? = transcriptRequest?.content else { return nil }
        return NotificationApprovalProjection.PendingRequest(
            id: request.id, allowOnce: nil, asksQuestion: NotificationApprovalProjection.asksQuestion(request))
    }

    func announceApproval(in sessionID: UUID, requestID: String? = nil) {
        guard let dockAttention, let session = store.sessions.first(where: { $0.id == sessionID }) else { return }
        if let requestID, pendingApproval(requestID, in: session) == nil { return }
        let id = requestID ?? newestPendingApproval(in: session)?.id ?? ""
        guard remoteControl != nil else {
            dockAttention.announceApproval(id, in: sessionID)
            return
        }
        Task {
            guard await alertsOnThisComputer(),
                  let current = store.sessions.first(where: { $0.id == sessionID }) else { return }
            if let requestID, pendingApproval(requestID, in: current) == nil { return }
            dockAttention.announceApproval(id, in: sessionID)
        }
    }

    func withdrawAnsweredApprovalNotifications(for sessionID: UUID) {
        guard let delivered = approvalNotificationIDs[sessionID], !delivered.isEmpty else { return }
        var waiting = Set<String>()
        if let session = store.sessions.first(where: { $0.id == sessionID }), session.status == .waitingForApproval {
            waiting = Set(pendingApprovals(in: session).map(\.id))
        } else {
            waiting = Set(sessionToolRequests(in: sessionID).map(\.id))
        }
        let answered = delivered.filter { $0.key.isEmpty || !waiting.contains($0.key) }
        guard !answered.isEmpty else { return }
        systemNotificationCenter.removeNotifications(identifiers: Array(answered.values).sorted())
        approvalNotificationIDs[sessionID] = delivered.filter { answered[$0.key] == nil }
        if approvalNotificationIDs[sessionID]?.isEmpty == true { approvalNotificationIDs[sessionID] = nil }
    }

    func withdrawApprovalNotifications(for sessionID: UUID) {
        var identifiers: [String] = []
        if let delivered = approvalNotificationIDs.removeValue(forKey: sessionID) {
            identifiers.append(contentsOf: delivered.values)
        }
        if let waits = browserHandoffWaits[sessionID] {
            identifiers.append(contentsOf: waits.map(\.notice))
        }
        if let wait = browserWaits[sessionID] {
            identifiers.append(Self.notice(wait))
        }
        if !identifiers.isEmpty {
            systemNotificationCenter.removeNotifications(identifiers: identifiers.sorted())
        }
        dockAttention?.forgetApprovals(in: sessionID)
    }

    static func shownFailure(_ detail: String) -> String {
        var read = detail.prefix(4000)
        if read.endIndex != detail.endIndex, let space = read.lastIndex(where: \.isWhitespace) { read = read[..<space] }
        let masked = RemoteSummary.masked(String(read))
        return masked.count > 1000 ? String(masked.prefix(999)) + "…" : masked
    }

    func withdrawQuestionsOfLastRun() async {
        let asked = await systemNotificationCenter.deliveredIdentifiers().filter(Self.asksInThisRunOnly)
        let current = Set(approvalNotificationIDs.values.flatMap(\.values)).union(BrowserHandoffNotices.pending)
            .union(browserWaits.values.map(Self.notice)).union(simulatorTools.handoffs.byTask.values.map(\.notice))
        let left = asked.filter { !current.contains($0) }
        if !left.isEmpty { systemNotificationCenter.removeNotifications(identifiers: left) }
    }

    static func asksInThisRunOnly(_ identifier: String) -> Bool {
        if identifier.hasPrefix("yardlet-session-") {
            return identifier.dropFirst("yardlet-session-".count + 36).hasPrefix("-\(SessionStatus.waitingForApproval.rawValue)")
        }
        return ["yardlet-handoff-", "yardlet-browser-wait-", "yardlet-simulator-handoff-"].contains(where: identifier.hasPrefix)
    }

    var sidebarSessions: [SessionRecord] {
        let listed = store.listedSessions
        return projects.visibleGroups(sessions: listed).flatMap(\.sessions) + projects.chats(sessions: listed)
    }

    var recentSidebarSessions: [SessionRecord] {
        let shown = Set(sidebarSessions.map(\.id))
        return store.listedSessions.filter { shown.contains($0.id) }
    }

    var attentionBadgeCount: Int {
        TaskAttentionProjection.count(in: sidebarSessions, details: taskAttentionDetails, shellBusy: shellBusySessionIDs)
            + remoteAttentionBadgeCount
    }

    func trackAttentionBadge() {
        guard let dockAttention else { return }
        withObservationTracking {
            dockAttention.show(count: attentionBadgeCount)
        } onChange: { [weak self] in
            Task { @MainActor in self?.trackAttentionBadge() }
        }
    }

    func refreshNotificationPermission() async {
        guard let dockAttention else { return }
        dockAttention.setBadgesAllowed(await systemNotificationCenter.allowsBadges())
    }
}
