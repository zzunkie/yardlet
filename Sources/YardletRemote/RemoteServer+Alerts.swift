import Foundation

extension RemoteServer {
    static let desktopPlatforms: Set<String> = ["macos", "windows", "linux"]
    static let phonePlatforms: Set<String> = ["ios", "android"]

    var hasConnectedPhone: Bool {
        connections.values.contains { $0.isEstablished && $0.isPhone && $0.receivesTaskEvents }
    }

    public func setHostPresence(_ read: (@Sendable () -> RemoteDeskPresence?)?) {
        hostPresence = read
    }

    public func reviewPresence() async {
        await reviewAlerts()
    }

    public func hostAlerts() -> Bool {
        let plan = alertPlan()
        return plan.alertsNobody || plan.desks.contains(.host)
    }

    func alertPlan() -> RemoteAlertPlan {
        let time = now()
        var desks: [RemoteAlertDesk: RemoteDeskPresence] = [:]
        if let host = hostPresence?() { desks[.host] = host }
        var phoneInUse = false
        for (id, connection) in connections where connection.isEstablished {
            if connection.isPhone {
                let activePhone = connection.reportsPresence ? connection.isPresent : connection.receivesTaskEvents
                if activePhone { phoneInUse = true }
            } else if let desk = connection.desk {
                desks[.connection(id)] = desk
            } else if connection.isPresent {
                desks[.connection(id)] = RemoteDeskPresence(isAway: false, lastInput: time)
            }
        }
        return RemoteAlertPlan.choose(desks: desks, phoneInUse: phoneInUse, hasPhone: phoneInUse || pushesAttention, at: time)
    }

    func takePresence(active: Bool, state: RemotePresenceState?, idleSeconds: Int?, shownTaskID: String?, on id: UUID) {
        guard let before = connections[id] else { return }
        let time = now()
        connections[id]?.isPresent = active
        connections[id]?.reportsPresence = true
        if before.isPhone {
            connections[id]?.desk = nil
            let shown = active ? shownTaskID : nil
            connections[id]?.shownTaskID = shown
            if let shown, shown != before.shownTaskID { taskSeen(shown, by: id) }
            return
        }
        let desk = state.map { RemoteDeskPresence(state: $0, idleSeconds: idleSeconds.map(Double.init), at: time) }
        connections[id]?.desk = desk
        let shown = desk?.state(at: time) == .active ? shownTaskID : nil
        connections[id]?.shownTaskID = shown
        if let shown, shown != before.shownTaskID { taskSeen(shown, by: id) }
    }

    func noteAlerts(_ events: [RemoteEvent]) -> RemoteAlertPlan? {
        for event in events {
            guard let taskID = event.taskId else { continue }
            if Self.rings(event), event.state == .waiting {
                alertedTasks[taskID] = event.requestId ?? ""
                ensureSweeper()
            } else if event.state != .waiting {
                alertedTasks[taskID] = nil
            }
        }
        guard events.contains(where: Self.rings) else { return nil }
        return alertPlan()
    }

    static func rings(_ event: RemoteEvent) -> Bool {
        event.event == .attention && pushes(event) == (true, true)
    }

    static func marked(_ event: RemoteEvent, plan: RemoteAlertPlan?, for id: UUID, _ connection: Connection) -> RemoteEvent {
        guard let plan, rings(event) else { return event }
        var event = event
        event.alert = connection.isPhone ? plan.phones : plan.desks.contains(.connection(id))
        return event
    }

    func reviewAlerts() async {
        releaseHeldPushes()
        guard !alertedTasks.isEmpty else { return }
        guard let host = hostPresence?(), host.state(at: now()) == .active else { return }
        let shown = await bridge.shownTaskIDs(among: Set(alertedTasks.keys))
        for taskID in shown where alertedTasks[taskID] != nil { taskSeen(taskID, by: nil) }
    }

    func taskSeen(_ taskID: String, by viewer: UUID?) {
        let collapse = RemotePushSeal.collapseKey(taskID: taskID)
        heldPushes.removeAll { $0.collapse == collapse }
        guard let request = alertedTasks.removeValue(forKey: taskID),
              let task = published?.tasks.first(where: { $0.id == taskID }), task.attention == .waiting else { return }
        var event = RemoteEvent(.attention)
        event.taskId = taskID
        event.title = task.title
        event.harnessName = task.harnessName
        event.state = .waiting
        event.previousState = .waiting
        event.indicator = task.indicator
        event.pendingRequest = task.pendingRequest
        event.requestId = request.isEmpty ? nil : request
        event.announces = false
        for (id, connection) in connections where connection.receivesTaskEvents && id != viewer {
            send(event, to: id)
        }
        if viewer != nil { Task { await bridge.taskSeenElsewhere(taskID) } }
        guard pushesAttention, rungRequests.hasShown(taskID) else { return }
        event.macName = configuration.server.name
        event.sentAt = RemoteJSON.milliseconds(now())
        rungRequests.pushed(event)
        deliver(HeldPush(payload: event, urgent: false, collapse: collapse))
    }
}
