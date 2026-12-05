import Foundation

/// What the server keeps of the browser tabs connections watch (§15.25).
struct RemoteServerTabs {
    /// One connection's watch: a task's tab list, the tab whose frames it takes, and the size it asks the tab to be drawn
    /// at.
    struct Watch {
        var taskID: String
        var tabID: String?
        var maxWidth: Int
        var maxHeight: Int
        var viewport: RemoteTabViewport?
        /// The list the connection was last told of.
        var listed: [RemoteBrowserTab]
        /// A new watch on the same connection starts over: a capture of an older one that ends late is dropped.
        var generation: Int
        /// Monotonic activity counter bumped on watch and input so the most recently active watcher sets the viewport.
        var activity: Int
        /// The tab drew since the last capture began; the first frame needs no drawing.
        var painted = true
        /// The last picture sent: the same picture again is not sent.
        var lastImage: Data?
        /// The watch's input may go on; watching the same tab again keeps it, anything else ends it.
        var permit: RemoteTabPermit
        /// The list alone (`listOnly`): no tab, and saved tabs are listed rather than opened.
        var listOnly = false
        /// A picture of the tab failed and the log said why, once per watch.
        var toldNoPicture = false
        /// The log said how large the watch's first picture is.
        var toldPicture = false
        /// How many frames may wait for their acknowledgement at once (`framesInFlight`).
        var framesInFlight = 1
    }

    /// One connection's frames, kept across its watches until it closes, so watching again neither skips an
    /// acknowledgement nor starts a capture beside one still running, nor comes sooner than the pace allows.
    struct Flow {
        /// The last frame's number.
        var frame = 0
        /// The frames sent that the client has yet to acknowledge, oldest first, and when each went.
        var unacknowledged: [(frame: Int, sentAt: Date)] = []
        var capturing = false
        /// How long after a capture the next may come: short after a change or input, longer while the picture stays.
        var interval: TimeInterval
        var nextCaptureAt: Date
        /// When the last look began.
        var lookedAt: Date?
        var timer: Task<Void, Never>?

        /// When enough of the unacknowledged frames are overdue for another to go while at most `allowed` wait; nil when
        /// one may go now as far as acknowledgements go.
        func roomAt(allowing allowed: Int, timeout: TimeInterval) -> Date? {
            guard unacknowledged.count >= allowed else { return nil }
            return unacknowledged[unacknowledged.count - allowed].sentAt.addingTimeInterval(timeout)
        }
    }

    var watches: [UUID: Watch] = [:]
    var flows: [UUID: Flow] = [:]
    var generation = 0
    var activity = 0
    /// What the bridge was last told is watched.
    var reported: Set<RemoteTabWatch> = []
    /// A task's list is read again at most this often, its changes batched.
    var listTimers: [String: Task<Void, Never>] = [:]
    /// Each connection's input, one after another and apart from its other requests, so letting a tab go never waits
    /// for the input before it.
    var inputs: [UUID: Task<Void, Never>] = [:]
    /// How many of each connection's inputs wait or run, at most `maxPendingTabInputs`.
    var pendingInputs: [UUID: Int] = [:]
    /// Each connection's open scroll slot: later scrolls merge into it so the bridge sees one scroll for a burst. A
    /// non-scroll input closes the slot, so a scroll after it starts a new one and runs in its own queue position.
    struct PendingScroll {
        var input: RemoteTabInput
        var merged: [(requestID: String, device: String?, taskID: String)]
        static let mergeLimit = 128
    }
    var scrollSlots: [Int: PendingScroll] = [:]
    /// The connection's slot that still accepts merges (the tail); nil when a non-scroll closed it.
    var tailScrollSlot: [UUID: Int] = [:]
    var nextScrollSlot = 0
    /// When each `tabInput` audit line was last written, by device, task, input kind and result.
    var auditedInputs: [String: Date] = [:]
    var auditedWatches: [String: Date] = [:]
}

/// A task's browser tabs on a connection (§15.25): `watchTab` lists them and starts the watched tab's frames, a frame goes
/// only while fewer than the watch's `framesInFlight` (one, or two when it asks) wait for their acknowledgement (or for
/// `tabFrameAckTimeout`), only when the tab drew something new, and at most every `tabFrameInterval` from the last
/// look's start (a tab that draws the same picture again is looked at less and
/// less often, up to `tabFrameIdleInterval`), and this pace belongs to the connection, whatever it watches. `tabInput`
/// reaches only the watched tab, in order, under a permit the watch's end revokes. Everything stops when the
/// connection lets the tab go, watches another, or closes; the bridge is told what is watched, so a tab nobody watches
/// paints, and is sized, as before.
extension RemoteServer {
    static let inputAuditWindow: TimeInterval = 60

    /// Acknowledging a frame the server sent cannot create more work than the frame itself; invalid, duplicate or foreign
    /// acknowledgements keep the normal traffic budget, as the terminal pattern does.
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
            lastImage: sameTab ? previous?.lastImage : nil, permit: sameTab ? previous?.permit ?? RemoteTabPermit() : RemoteTabPermit(),
            listOnly: listOnly, framesInFlight: framesInFlight)
        // The pace stays the connection's; only a look scheduled for the last watch is redone for this one.
        if tabs.flows[id] == nil {
            tabs.flows[id] = RemoteServerTabs.Flow(interval: configuration.tabFrameInterval, nextCaptureAt: now())
        }
        tabs.flows[id]?.timer?.cancel()
        tabs.flows[id]?.timer = nil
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

    /// Any frame of the connection's, by its number: one sent under a watch it has since replaced counts too. The client
    /// has the frames sent before it as well: they came first on the connection.
    func acknowledgeTabFrame(_ requestID: String, taskID: String, tabID: String, frame: Int, on id: UUID) {
        if var flow = tabs.flows[id], let index = flow.unacknowledged.firstIndex(where: { $0.frame == frame }) {
            flow.unacknowledged.removeFirst(index + 1)
            // A look waiting for this acknowledgement can come now.
            flow.timer?.cancel()
            flow.timer = nil
            tabs.flows[id] = flow
            scheduleTabFrame(on: id)
        }
        respond(RemoteResponse(re: requestID), to: id)
    }

    /// Checks the input and queues it behind the connection's earlier input; the request handling goes on meanwhile.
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
        // Promote this watcher's viewport priority when it actively drives the tab.
        let activity = tabs.activity + 1
        tabs.activity = activity
        tabs.watches[id]?.activity = activity
        Task { await self.reportWatchedTabs() }
        // Consecutive scrolls that queue behind earlier input merge into one slot: the bridge sees a single scroll for
        // the burst, all merged requests answered with the bridge's actual result once it runs. Because merging does not
        // add a queue task, it is checked before the pending-input limit so continuous scrolls are not rate-limited when
        // the queue is full. A non-scroll input closes the slot; a scroll after it starts its own slot in queue order.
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
            tabs.tailScrollSlot[id] = nil
        }
        // Input waiting behind a slow page is bounded too, beside the messages the connection may hold (§7).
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
        // What the input does shows soon: the next look comes the short interval after the last one began, at once when
        // that has passed, rather than after a wait for a picture that stayed the same.
        guard error == nil, tabs.watches[id]?.tabID == tabID, var flow = tabs.flows[id] else { return }
        flow.interval = configuration.tabFrameInterval
        flow.nextCaptureAt = min(flow.nextCaptureAt, (flow.lookedAt ?? now()).addingTimeInterval(configuration.tabFrameInterval))
        if flow.timer != nil, !flow.capturing,
           flow.roomAt(allowing: tabs.watches[id]?.framesInFlight ?? 1, timeout: configuration.tabFrameAckTimeout) == nil {
            flow.timer?.cancel()
            flow.timer = nil
        }
        tabs.flows[id] = flow
        scheduleTabFrame(on: id)
    }

    /// The connection let its watch go (`closing` false: its pace stays, for a watch that follows), or closed.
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

    // MARK: - Frames

    func tabPainted(taskID: String, tabID: String) {
        for (id, watch) in tabs.watches where watch.taskID == taskID && watch.tabID == tabID {
            tabs.watches[id]?.painted = true
            scheduleTabFrame(on: id)
        }
    }

    /// Looks at the tab again once fewer frames than the watch allows wait for their acknowledgement (or theirs is
    /// overdue), the tab drew since, and the connection's interval passed.
    private func scheduleTabFrame(on id: UUID) {
        guard let watch = tabs.watches[id], watch.tabID != nil, watch.painted, let flow = tabs.flows[id], !flow.capturing,
              flow.timer == nil else { return }
        var wakeAt = flow.nextCaptureAt
        if let room = flow.roomAt(allowing: watch.framesInFlight, timeout: configuration.tabFrameAckTimeout) {
            wakeAt = max(wakeAt, room)
        }
        let delay = max(0, wakeAt.timeIntervalSince(now()))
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
        // A frame whose acknowledgement is overdue no longer holds the next back (a client that lost it).
        let looking = now()
        flow.unacknowledged.removeAll { looking >= $0.sentAt.addingTimeInterval(configuration.tabFrameAckTimeout) }
        guard flow.unacknowledged.count < watch.framesInFlight else {
            // Still due: an acknowledgement reschedules; otherwise this look waits out the timeout.
            tabs.flows[id] = flow
            scheduleTabFrame(on: id)
            return
        }
        flow.capturing = true
        // The slot is taken when the look begins, whatever comes of it, so no watch looks again sooner; the look's own
        // time counts toward the pace.
        let began = now()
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
            // The watch changed meanwhile: its own look follows.
            scheduleTabFrame(on: id)
            return
        }
        let time = now()
        switch result {
        case let .success(frame) where frame.image == current.lastImage || frame.image.count > RemoteProtocol.maxTabFrameBytes:
            // Nothing new to show (or too large to send): looked at less often until the tab changes.
            pace.interval = min(pace.interval * 2, configuration.tabFrameIdleInterval)
            pace.nextCaptureAt = time.addingTimeInterval(pace.interval)
        case let .success(frame):
            pace.frame += 1
            pace.unacknowledged.append((pace.frame, time))
            current.lastImage = frame.image
            pace.interval = configuration.tabFrameInterval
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
            // A picture of one color takes a few KB, and a drawn page far more: the log tells a client that saw an empty
            // page from one that got a page's picture, without keeping any of it.
            if !current.toldPicture, let connection = connections[id] {
                current.toldPicture = true
                RemoteLog.notice("Remote: \(Self.describe(connection)) gets a picture of the tab it watches: "
                    + "\(frame.width)x\(frame.height), \(frame.image.count) bytes")
            }
        case let .failure(error):
            // A page that cannot be pictured now (a dialog over it, its renderer gone, a file outside the task's): tried
            // again later. The client waits for a picture meanwhile, so the log says why, once per watch.
            if !current.toldNoPicture, let connection = connections[id] {
                current.toldNoPicture = true
                RemoteLog.notice("Remote: \(Self.describe(connection)) gets no picture of the tab it watches: \(error.message)")
            }
            current.painted = true
            pace.interval = configuration.tabFrameIdleInterval
            pace.nextCaptureAt = time.addingTimeInterval(pace.interval)
        }
        tabs.watches[id] = current
        tabs.flows[id] = pace
        scheduleTabFrame(on: id)
    }

    // MARK: - Copies

    /// The watched tab's page copied text after a connection's own input (the bridge checked that): it goes to that
    /// connection alone, while that very watch holds, so the client puts it on its own clipboard. A longer copy than
    /// `maxTabCopyBytes` goes nowhere rather than cut.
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

    // MARK: - The list

    /// A watched task's tabs may have changed: read again shortly, batched, and tell the connections that watch it.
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
        // Saved tabs open again only for a watch of a tab, as its `watchTab` opened them.
        let opening = tabs.watches.values.contains { $0.taskID == taskID && !$0.listOnly }
        let listed = (try? await (opening ? bridge.browserTabs(taskID: taskID) : bridge.browserTabList(taskID: taskID)).get()) ?? []
        var watchesChanged = false
        for (id, watch) in tabs.watches where watch.taskID == taskID && watch.listed != listed {
            tabs.watches[id]?.listed = listed
            // A tab that closed has no more frames or input; the client watches another.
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

    /// The audit log gets the kind of input and its task, never what was typed, the same line at most once a minute; a
    /// copy sent to the device (`tabCopied`) likewise, never what was copied.
    private func auditInput(device: String?, task: String, kind: String?, result: String, type: String = "tabInput") {
        let time = now()
        tabs.auditedInputs = tabs.auditedInputs.filter { time.timeIntervalSince($0.value) < Self.inputAuditWindow }
        let key = [device ?? "", task, type, kind ?? "", result].joined(separator: "\u{0}")
        guard tabs.auditedInputs[key] == nil else { return }
        tabs.auditedInputs[key] = time
        audit?.record(device: device, type: type, task: task, input: kind, result: result, at: time)
    }
}
