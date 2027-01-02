struct RemoteRungRequests {
    private struct Rung {
        var requests: Set<String> = []
        var shown: String?
    }

    private var tasks: [String: Rung] = [:]
    private var finishes: Set<String> = []

    mutating func worthPushing(_ event: RemoteEvent) -> RemoteEvent? {
        guard let taskID = event.taskId else { return event }
        if event.previousState == .unread, event.state == .active || event.state == .idle {
            return finishes.remove(taskID) == nil ? nil : event
        }
        guard event.state == .waiting else {
            tasks[taskID] = nil
            return event
        }
        guard event.announces == false, let request = event.requestId else { return event }
        if tasks[taskID]?.shown == request { return nil }
        guard tasks[taskID]?.requests.contains(request) != true else { return event }
        var event = event
        event.announces = nil
        return event
    }

    func hasShown(_ taskID: String) -> Bool {
        tasks[taskID]?.shown != nil
    }

    func hasLiveNotice(_ taskID: String) -> Bool {
        tasks[taskID]?.shown != nil || finishes.contains(taskID)
    }

    mutating func pushed(_ event: RemoteEvent) {
        if let taskID = event.taskId, event.state == .unread, event.announces != false { finishes.insert(taskID) }
        guard event.state == .waiting, let taskID = event.taskId, let request = event.requestId else { return }
        guard event.announces != false else {
            tasks[taskID]?.shown = nil
            return
        }
        tasks[taskID, default: Rung()].requests.insert(request)
        tasks[taskID]?.shown = request
    }

    mutating func forget(_ taskID: String) {
        tasks[taskID] = nil
        finishes.remove(taskID)
    }
}
