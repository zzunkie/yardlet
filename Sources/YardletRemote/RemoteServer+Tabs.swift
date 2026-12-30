import Foundation

struct RemoteServerTabs {
    struct Watch {
        var taskID: String
        var tabID: String?
        var maxWidth: Int
        var maxHeight: Int
        var viewport: RemoteTabViewport?
        var listed: [RemoteBrowserTab]
        var generation: Int
        var activity: Int
        var painted = true
        var lastImage: Data?
        var lastIsCoarse = false
        var permit: RemoteTabPermit
        var listOnly = false
        var toldNoPicture = false
        var toldPicture = false
        var framesInFlight = 1
    }

    struct Flow {
        var frame = 0
        var unacknowledged: [(frame: Int, sentAt: Date)] = []
        var capturing = false
        var interval: TimeInterval
        var nextCaptureAt: Date
        var lookedAt: Date?
        var failures = 0
        var timer: Task<Void, Never>?

        func roomAt(allowing allowed: Int, timeout: TimeInterval) -> Date? {
            guard unacknowledged.count >= allowed else { return nil }
            return unacknowledged[unacknowledged.count - allowed].sentAt.addingTimeInterval(timeout)
        }

        func waitAfterNoChange(took: TimeInterval, still: TimeInterval, longest: TimeInterval) -> TimeInterval {
            min(interval * 2, longest, max(still, took * 5))
        }

        mutating func waitAfterFailure(_ code: RemoteErrorCode, took: TimeInterval, first: TimeInterval,
                                       longest: TimeInterval) -> TimeInterval {
            guard code == .unavailable else { return longest }
            defer { failures += 1 }
            return min(longest, max(first * Double(1 << min(failures, 10)), took))
        }
    }

    var watches: [UUID: Watch] = [:]
    var flows: [UUID: Flow] = [:]
    var generation = 0
    var activity = 0
    var reported: Set<RemoteTabWatch> = []
    var listTimers: [String: Task<Void, Never>] = [:]
    var inputs: [UUID: Task<Void, Never>] = [:]
    var pendingInputs: [UUID: Int] = [:]
    struct PendingScroll {
        var input: RemoteTabInput
        var merged: [(requestID: String, device: String?, taskID: String)]
        static let mergeLimit = 128
    }
    var scrollSlots: [Int: PendingScroll] = [:]
    var tailScrollSlot: [UUID: Int] = [:]
    var nextScrollSlot = 0
    var auditedInputs: [String: Date] = [:]
    var auditedWatches: [String: Date] = [:]
}

extension RemoteServer {
    static let inputAuditWindow: TimeInterval = 60

    func isExpectedTabFrameAcknowledgement(_ request: RemoteRequest, on connection: UUID) -> Bool {
        guard case let .tabFrameAck(taskID, tabID, frame) = request,
              let watch = tabs.watches[connection], watch.taskID == taskID, watch.tabID == tabID,
              watch.permit.isValid,
              let flow = tabs.flows[connection],
              flow.unacknowledged.contains(where: { $0.frame == frame }) else { return false }
        return true
    }

    func watchTab(_ requestID: String, taskID: String, tabID: String?, maxWidth: Int?, maxHeight: Int?,
                  viewport: RemoteTabViewport?, listOnly: Bool = false, framesInFlight: Int = 1, on id: UUID) async {
        let device = connections[id]?.deviceID
        let listed: [RemoteBrowserTab]
        switch listOnly ? await bridge.browserTabList(taskID: taskID) : await bridge.browserTabs(taskID: taskID) {
        case let .success(found):
            listed = found
        case let .failure(error):
            respond(.failure(requestID, error), to: id)
            auditWatch(device: device, task: taskID, result: error.code.rawValue)
            return
        }
        if let tabID, !listed.contains(where: { $0.tabId == tabID }) {
            respond(.failure(requestID, RemoteError(.notFound, "The task has no such tab")), to: id)
            return
        }
        guard canContinueRequest(on: id, deviceID: device) else {
            respond(.failure(requestID, RemoteError(.notAllowed)), to: id)
            return
        }
        let chosen = listOnly ? nil : tabID ?? listed.first(where: { $0.active == true })?.tabId ?? listed.first?.tabId
        let previous = tabs.watches[id]
        let sameTab = previous.map { $0.taskID == taskID && $0.tabID == chosen && chosen != nil } ?? false
        if !sameTab { previous?.permit.revoke(); tabs.tailScrollSlot[id] = nil }
        let generation = tabs.generation + 1
        let activity = tabs.activity + 1
        tabs.generation = generation
        tabs.activity = activity
        tabs.watches[id] = RemoteServerTabs.Watch(
            taskID: taskID, tabID: chosen,
            maxWidth: min(maxWidth ?? RemoteProtocol.defaultTabFrameWidth, RemoteProtocol.maxTabFrameSide),
            maxHeight: min(maxHeight ?? RemoteProtocol.defaultTabFrameHeight, RemoteProtocol.maxTabFrameSide),
            viewport: viewport, listed: listed, generation: generation, activity: activity,
            lastImage: sameTab ? previous?.lastImage : nil,
            lastIsCoarse: sameTab && previous?.lastIsCoarse == true,
            permit: sameTab ? previous?.permit ?? RemoteTabPermit() : RemoteTabPermit(),
            listOnly: listOnly, framesInFlight: framesInFlight)
        if tabs.flows[id] == nil {
            tabs.flows[id] = RemoteServerTabs.Flow(interval: configuration.tabFrameInterval, nextCaptureAt: steady())
        }
        tabs.flows[id]?.timer?.cancel()
        tabs.flows[id]?.timer = nil
        if !sameTab { tabs.flows[id]?.failures = 0 }
        var response = RemoteResponse(re: requestID)
        response.taskId = taskID
        response.tabId = chosen
        response.tabs = listed
        respond(response, to: id)
        auditWatch(device: device, task: taskID, result: "ok")
        await reportWatchedTabs()
        scheduleTabFrame(on: id)
    }

    func unwatchTab(_ requestID: String, taskID: String, on id: UUID) {
        if tabs.watches[id]?.taskID == taskID { endTabWatch(on: id, closing: false) }
        respond(RemoteResponse(re: requestID), to: id)
    }

    func acknowledgeTabFrame(_ requestID: String, taskID: String, tabID: String, frame: Int, on id: UUID) {
        if var flow = tabs.flows[id], let index = flow.unacknowledged.firstIndex(where: { $0.frame == frame }) {
            flow.unacknowledged.removeFirst(index + 1)
            flow.timer?.cancel()
            flow.timer = nil
            tabs.flows[id] = flow
            scheduleTabFrame(on: id)
        }
        respond(RemoteResponse(re: requestID), to: id)
    }

    func tabInput(_ requestID: String, taskID: String, tabID: String, input: RemoteTabInput, on id: UUID) {
        let device = connections[id]?.deviceID
        let refusal: RemoteError? = if let problem = input.problem {
            problem
        } else if let watch = tabs.watches[id], watch.taskID == taskID, watch.tabID == tabID {
            nil
        } else {
            RemoteError(.notAllowed, "Watch the tab first")
        }
        if let refusal {
            respond(.failure(requestID, refusal), to: id)
            auditInput(device: device, task: taskID, kind: input.kind.rawValue, result: refusal.code.rawValue)
            return
        }
        guard let permit = tabs.watches[id]?.permit else { return }
        let activity = tabs.activity + 1
        tabs.activity = activity
        tabs.watches[id]?.activity = activity
        Task { await self.reportWatchedTabs() }
        if input.kind == .scroll, let slot = tabs.tailScrollSlot[id], var pending = tabs.scrollSlots[slot] {
            let candidate = RemoteTabInput(kind: .scroll, x: input.x, y: input.y,
                                           deltaX: (pending.input.deltaX ?? 0) + (input.deltaX ?? 0),
                                           deltaY: (pending.input.deltaY ?? 0) + (input.deltaY ?? 0),
                                           modifiers: input.modifiers)
            if pending.input.modifiers == input.modifiers,
               pending.merged.count < RemoteServerTabs.PendingScroll.mergeLimit,
               candidate.problem == nil || ((candidate.deltaX ?? 0) == 0 && (candidate.deltaY ?? 0) == 0) {
                pending.input = candidate
                pending.merged.append((requestID: requestID, device: device, taskID: taskID))
                tabs.scrollSlots[slot] = pending
                return
            }
        }
        guard tabs.pendingInputs[id, default: 0] < RemoteProtocol.maxPendingTabInputs else {
            respond(.failure(requestID, RemoteError(.rateLimited, "Too much input waits for the page")), to: id)
            auditInput(device: device, task: taskID, kind: input.kind.rawValue, result: RemoteErrorCode.rateLimited.rawValue)
            return
        }
        if input.kind != .scroll { tabs.tailScrollSlot[id] = nil }
        var scrollSlot: Int? = nil
        if input.kind == .scroll {
            let slot = tabs.nextScrollSlot
            tabs.nextScrollSlot += 1
            tabs.scrollSlots[slot] = RemoteServerTabs.PendingScroll(input: input, merged: [])
            tabs.tailScrollSlot[id] = slot
            scrollSlot = slot
        }
        tabs.pendingInputs[id, default: 0] += 1
        let earlier = tabs.inputs[id]
        tabs.inputs[id] = Task { [weak self] in
            await earlier?.value
            await self?.performTabInput(requestID, taskID: taskID, tabID: tabID, input: input,
                                        scrollSlot: scrollSlot, permit: permit, device: device, on: id)
        }
    }

    private func performTabInput(_ requestID: String, taskID: String, tabID: String, input: RemoteTabInput,
                                 scrollSlot: Int?, permit: RemoteTabPermit, device: String?, on id: UUID) async {
        defer { if let left = tabs.pendingInputs[id] { tabs.pendingInputs[id] = left > 1 ? left - 1 : nil } }
        let dispatched: RemoteTabInput
        var mergedRequests: [(requestID: String, device: String?, taskID: String)] = []
        if let scrollSlot, let pending = tabs.scrollSlots.removeValue(forKey: scrollSlot) {
            if tabs.tailScrollSlot[id] == scrollSlot { tabs.tailScrollSlot[id] = nil }
            dispatched = pending.input
            mergedRequests = pending.merged
        } else {
            dispatched = input
        }
        let error: RemoteError?
        if !permit.isValid {
            error = RemoteError(.notAllowed, "The watch ended")
        } else if dispatched.kind == .scroll, (dispatched.deltaX ?? 0) == 0, (dispatched.deltaY ?? 0) == 0 {
            error = nil
        } else {
            error = await bridge.tabInput(taskID: taskID, tabID: tabID, input: dispatched, permit: permit)
        }
        let response = error.map { RemoteResponse.failure(requestID, $0) } ?? RemoteResponse(re: requestID)
        let result = error?.code.rawValue ?? "ok"
        respond(response, to: id)
        auditInput(device: device, task: taskID, kind: input.kind.rawValue, result: result)
        for merged in mergedRequests {
            respond(error.map { .failure(merged.requestID, $0) } ?? RemoteResponse(re: merged.requestID), to: id)
            auditInput(device: merged.device, task: merged.taskID, kind: RemoteTabInput.Kind.scroll.rawValue, result: result)
        }
        guard error == nil, tabs.watches[id]?.tabID == tabID, var flow = tabs.flows[id] else { return }
        flow.interval = configuration.tabFrameInterval
        flow.nextCaptureAt = min(flow.nextCaptureAt, (flow.lookedAt ?? steady()).addingTimeInterval(configuration.tabFrameInterval))
        if flow.timer != nil, !flow.capturing,
           flow.roomAt(allowing: tabs.watches[id]?.framesInFlight ?? 1, timeout: configuration.tabFrameAckTimeout) == nil {
            flow.timer?.cancel()
            flow.timer = nil
        }
        tabs.flows[id] = flow
        scheduleTabFrame(on: id)
    }

    func endTabWatch(on id: UUID, closing: Bool = true) {
        let watch = tabs.watches.removeValue(forKey: id)
        watch?.permit.revoke()
        tabs.tailScrollSlot[id] = nil
        tabs.flows[id]?.timer?.cancel()
        tabs.flows[id]?.timer = nil
        if closing {
            tabs.flows[id] = nil
            tabs.inputs[id] = nil
            tabs.pendingInputs[id] = nil
        }
        if watch != nil { Task { await self.reportWatchedTabs() } }
    }

    func tabPainted(taskID: String, tabID: String) {
        for (id, watch) in tabs.watches where watch.taskID == taskID && watch.tabID == tabID {
            tabs.watches[id]?.painted = true
            scheduleTabFrame(on: id)
        }
    }

    private func scheduleTabFrame(on id: UUID) {
        guard let watch = tabs.watches[id], watch.tabID != nil, watch.painted, let flow = tabs.flows[id], !flow.capturing,
              flow.timer == nil else { return }
        var wakeAt = flow.nextCaptureAt
        if let room = flow.roomAt(allowing: watch.framesInFlight, timeout: configuration.tabFrameAckTimeout) {
            wakeAt = max(wakeAt, room)
        }
        let delay = max(0, wakeAt.timeIntervalSince(steady()))
        let generation = watch.generation
        tabs.flows[id]?.timer = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled else { return }
            await self?.captureTabFrame(on: id, generation: generation)
        }
    }

    private func captureTabFrame(on id: UUID, generation: Int) async {
        tabs.flows[id]?.timer = nil
        guard var watch = tabs.watches[id], watch.generation == generation, let tabID = watch.tabID,
              var flow = tabs.flows[id], !flow.capturing else { return }
        let looking = steady()
        flow.unacknowledged.removeAll { looking >= $0.sentAt.addingTimeInterval(configuration.tabFrameAckTimeout) }
        guard flow.unacknowledged.count < watch.framesInFlight else {
            tabs.flows[id] = flow
            scheduleTabFrame(on: id)
            return
        }
        flow.capturing = true
        let began = steady()
        flow.lookedAt = began
        flow.nextCaptureAt = began.addingTimeInterval(configuration.tabFrameInterval)
        watch.painted = false
        tabs.flows[id] = flow
        tabs.watches[id] = watch
        let result = await bridge.captureTab(taskID: watch.taskID, tabID: tabID, maxWidth: watch.maxWidth,
                                             maxHeight: watch.maxHeight)
        tabs.flows[id]?.capturing = false
        guard var current = tabs.watches[id], current.generation == generation, current.tabID == tabID,
              var pace = tabs.flows[id] else {
            scheduleTabFrame(on: id)
            return
        }
        let time = steady()
        let waitWithoutChange = pace.waitAfterNoChange(took: time.timeIntervalSince(began),
                                                       still: configuration.tabFrameStillInterval,
                                                       longest: configuration.tabFrameIdleInterval)
        if case .success = result { pace.failures = 0 }
        switch result {
        case let .success(frame) where frame.image == current.lastImage || frame.image.count > RemoteProtocol.maxTabFrameBytes:
            pace.interval = waitWithoutChange
            pace.nextCaptureAt = time.addingTimeInterval(pace.interval)
        case let .success(frame):
            pace.frame += 1
            pace.unacknowledged.append((pace.frame, time))
            let onlySharpens = current.lastIsCoarse && !frame.isCoarse
            current.lastImage = frame.image
            current.lastIsCoarse = frame.isCoarse
            pace.interval = onlySharpens ? waitWithoutChange : configuration.tabFrameInterval
            pace.nextCaptureAt = began.addingTimeInterval(pace.interval)
            var event = RemoteEvent(.tabFrame)
            event.taskId = current.taskID
            event.tabId = tabID
            event.frame = pace.frame
            event.image = frame.image
            event.mediaType = frame.mediaType
            event.width = frame.width
            event.height = frame.height
            event.viewportWidth = frame.viewportWidth
            event.viewportHeight = frame.viewportHeight
            send(event, to: id)
            if !current.toldPicture, let connection = connections[id] {
                current.toldPicture = true
                RemoteLog.notice("Remote: \(Self.describe(connection)) gets a picture of the tab it watches: "
                    + "\(frame.width)x\(frame.height), \(frame.image.count) bytes")
            }
        case let .failure(error):
            if !current.toldNoPicture, let connection = connections[id] {
                current.toldNoPicture = true
                RemoteLog.notice("Remote: \(Self.describe(connection)) gets no picture of the tab it watches: \(error.message)")
            }
            current.painted = true
            pace.interval = pace.waitAfterFailure(error.code, took: time.timeIntervalSince(began),
                                                  first: configuration.tabFrameRetryInterval,
                                                  longest: configuration.tabFrameIdleInterval)
            pace.nextCaptureAt = time.addingTimeInterval(pace.interval)
        }
        tabs.watches[id] = current
        tabs.flows[id] = pace
        scheduleTabFrame(on: id)
    }

    func tabCopied(taskID: String, tabID: String, text: String, permit: UUID) {
        guard !text.isEmpty, let (id, watch) = tabs.watches.first(where: {
            $0.value.permit.id == permit && $0.value.permit.isValid && $0.value.taskID == taskID && $0.value.tabID == tabID
        }) else { return }
        let device = connections[id]?.deviceID
        guard text.utf8.count <= RemoteProtocol.maxTabCopyBytes else {
            auditInput(device: device, task: watch.taskID, kind: nil, result: RemoteErrorCode.tooLarge.rawValue, type: "tabCopied")
            return
        }
        var event = RemoteEvent(.tabCopied)
        event.taskId = taskID
        event.tabId = tabID
        event.text = text
        send(event, to: id)
        auditInput(device: device, task: watch.taskID, kind: nil, result: "ok", type: "tabCopied")
    }

    func browserTabsChanged(_ taskID: String) {
        guard tabs.listTimers[taskID] == nil, tabs.watches.values.contains(where: { $0.taskID == taskID }) else { return }
        let interval = configuration.tasksInterval
        tabs.listTimers[taskID] = Task { [weak self] in
            try? await Task.sleep(for: interval)
            await self?.refreshBrowserTabs(taskID)
        }
    }

    private func refreshBrowserTabs(_ taskID: String) async {
        tabs.listTimers[taskID] = nil
        guard tabs.watches.values.contains(where: { $0.taskID == taskID }) else { return }
        let opening = tabs.watches.values.contains { $0.taskID == taskID && !$0.listOnly }
        let listed = (try? await (opening ? bridge.browserTabs(taskID: taskID) : bridge.browserTabList(taskID: taskID)).get()) ?? []
        var watchesChanged = false
        for (id, watch) in tabs.watches where watch.taskID == taskID && watch.listed != listed {
            tabs.watches[id]?.listed = listed
            if let tabID = watch.tabID, !listed.contains(where: { $0.tabId == tabID }) {
                watch.permit.revoke()
                tabs.watches[id]?.tabID = nil
                tabs.tailScrollSlot[id] = nil
                tabs.flows[id]?.timer?.cancel()
                tabs.flows[id]?.timer = nil
                watchesChanged = true
            }
            var event = RemoteEvent(.browserTabsChanged)
            event.taskId = taskID
            event.tabs = listed
            send(event, to: id)
        }
        if watchesChanged { await reportWatchedTabs() }
    }

    func reportWatchedTabs() async {
        struct Key: Hashable {
            var taskID: String
            var tabID: String?
        }
        var active: [Key: (activity: Int, viewport: RemoteTabViewport?)] = [:]
        for watch in tabs.watches.values {
            let key = Key(taskID: watch.taskID, tabID: watch.tabID)
            let viewport = watch.tabID == nil ? nil : watch.viewport
            if let existing = active[key] {
                if viewport != nil && (existing.viewport == nil || watch.activity > existing.activity) {
                    active[key] = (watch.activity, viewport)
                }
            } else {
                active[key] = (watch.activity, viewport)
            }
        }
        let watched = Set(active.map { RemoteTabWatch(taskID: $0.key.taskID, tabID: $0.key.tabID, viewport: $0.value.viewport) })
        guard watched != tabs.reported else { return }
        tabs.reported = watched
        await bridge.setWatchedTabs(watched)
    }

    private func auditWatch(device: String?, task: String, result: String) {
        let time = now()
        tabs.auditedWatches = tabs.auditedWatches.filter { time.timeIntervalSince($0.value) < Self.inputAuditWindow }
        let key = [device ?? "", task, result].joined(separator: "\u{0}")
        guard tabs.auditedWatches[key] == nil else { return }
        tabs.auditedWatches[key] = time
        audit?.record(device: device, type: "watchTab", task: task, result: result, at: time)
    }

    private func auditInput(device: String?, task: String, kind: String?, result: String, type: String = "tabInput") {
        let time = now()
        tabs.auditedInputs = tabs.auditedInputs.filter { time.timeIntervalSince($0.value) < Self.inputAuditWindow }
        let key = [device ?? "", task, type, kind ?? "", result].joined(separator: "\u{0}")
        guard tabs.auditedInputs[key] == nil else { return }
        tabs.auditedInputs[key] = time
        audit?.record(device: device, type: type, task: task, input: kind, result: result, at: time)
    }
}
