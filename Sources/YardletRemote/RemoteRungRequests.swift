struct RemoteRungRequests {
    private struct Rung {
        var requests: Set<String> = []
        var shown: String?
    }

    private var tasks: [String: Rung] = [:]

    mutating func worthPushing(_ event: RemoteEvent) -> RemoteEvent? {
        guard let taskID = event.taskId else { return event }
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

    mutating func pushed(_ event: RemoteEvent) {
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
    }
}
