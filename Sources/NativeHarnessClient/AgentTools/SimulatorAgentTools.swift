import Foundation
import YardletAgentTools

/// How `simulator_attach` left the task's side panel.
enum SimulatorPanelShowing: Equatable, Sendable {
    /// The panel shows the Simulator tab the device was attached in.
    case shown
    /// The person was using another tab of the panel: the Simulator tab stands beside it, and the panel stays on theirs.
    case besidePersonsTab
    /// No panel of this Yardlet shows the task.
    case notShown
}

/// Runs the simulator tools (`SimulatorToolCatalog`, docs/SIMULATOR.md, "Agent tools") against the devices the calling
/// task attached, through the simulator center (`SimulatorCenter`) and each platform's driver
/// (`SimulatorDeviceDriving`). The checks that keep an agent to its own devices live here, in code: a tool acts only on
/// a device attached in one of the task's Simulator tabs, which only `simulator_attach` or the person attaches, the one
/// its `device` names or, without one, the task's only device or that of its Simulator tab used last
/// (`targetDevice`); the person allows each device before a task's agent first uses it, and the approval holds for
/// that task only (`SimulatorApprovals`), except that a simulator or an emulator needs none in a task that runs without
/// asking, while a real Android device is asked about whatever the task's permission mode, its card saying what the
/// device can reach; positions stay on the screen, and durations, counts and text within their limits; a snapshot's
/// text is scrubbed as the browser tools' results are. `simulator_handoff` hands the attached device to the person
/// and waits, as `browser_handoff` hands a tab over.
@MainActor
final class SimulatorAgentTools {
    /// How long after the person's last input on a device the tools say they are using it, as the browser tools say
    /// of a tab (`BrowserHostClient.personUseWindow`).
    static let personUseWindow: TimeInterval = 30
    /// How long a tap holds when the call gives no duration.
    static let tapHold = 0.08
    /// How often a swipe moves its finger.
    static let swipeStep = 0.016
    /// At most this many devices go into a message that lists them; `simulator_list` lists them all.
    static let listedDeviceLimit = 30

    var center: @MainActor () -> SimulatorCenter
    let approvals: SimulatorApprovals
    /// The devices handed to the person, which the tasks' Simulator tabs show.
    let handoffs = SimulatorHandoffs()
    var drivers: [SimulatorPlatform: any SimulatorDeviceDriving]
    /// Asks the person, on a card in the calling task, to let the task's agent use the device, and waits for the
    /// answer: true to go ahead. The app asks (`AppModel.asksToUseSimulator`); without it (tests) the answer is no.
    var askPerson: @MainActor (SimulatorDevice, UUID) async -> Bool = { _, _ in false }
    /// Whether the task asks the person before its tools act: false for one that runs without asking (Bypass
    /// permissions, Full access; `AppModel.sessionToolAsksPerson`), whose agent uses a simulator or an emulator
    /// without a card.
    var taskAsksPerson: @MainActor (UUID) -> Bool = { _ in true }
    /// Shows one of the task's Simulator tabs, by its key, unless the person is using another tab of its panel.
    var showPanel: @MainActor (UUID, UUID) -> SimulatorPanelShowing = { _, _ in .notShown }
    /// The keys of the task's open Simulator tabs, the one used last first: where an attach goes when no tab has its
    /// device, and whose device a tool acts on when the call names none.
    var panelTabs: @MainActor (UUID) -> [UUID] = { _ in [] }
    /// When the person last used the device in a Simulator tab.
    var lastPersonInput: @MainActor (SimulatorDeviceIdentity) -> Date? = { _ in nil }
    /// A task's title, for a device another task's agent uses.
    var taskTitle: @MainActor (UUID) -> String? = { _ in nil }
    var now: @MainActor () -> Date = { Date() }
    /// A device was handed to the person: the app shows the task's Simulator tab and notifies them.
    var handoffStarted: @MainActor (UUID, SimulatorDevice, SimulatorHandoff) -> Void = { _, _, _ in }
    /// The longest one call from the task's harness may wait (`SessionToolPolicy.waitCeiling`).
    var handoffWaitCeiling: @MainActor (UUID) -> Duration = { _ in .seconds(25 * 60) }
    /// How often `simulator_handoff` reads the person's answer.
    var handoffPollInterval: Duration = .milliseconds(250)
    /// What no result may carry: values the browser's vault filled and text shaped like a key or token, as the
    /// browser tools' results lose them (`AgentToolBroker.scrubPageText`).
    var scrub: @MainActor (String) -> String = { CredentialText.scrub($0) }
    /// The waits inside a tap or a swipe; tests pass one that does not wait.
    var sleep: @Sendable (Double) async -> Void = { seconds in
        try? await Task.sleep(for: .milliseconds(Int64((seconds * 1000).rounded())))
    }

    /// Each task's latest snapshot of each of its devices: the elements its references name.
    private var snapshots: [UUID: [SimulatorDeviceIdentity: [String: SimulatorSnapshot.Target]]] = [:]

    init(center: @escaping @MainActor () -> SimulatorCenter, approvals: SimulatorApprovals,
         drivers: [SimulatorPlatform: any SimulatorDeviceDriving] = [:]) {
        self.center = center
        self.approvals = approvals
        self.drivers = drivers
    }

    func run(tool: String, arguments: ToolJSON, task: UUID) async -> AgentToolResult {
        guard center().isEnabled else { return Self.featureOff }
        switch tool {
        case SimulatorToolCatalog.list: return await list(for: task)
        case SimulatorToolCatalog.attach: return await attach(arguments, task: task)
        case SimulatorToolCatalog.detach: return detach(arguments, task: task)
        case SimulatorToolCatalog.handoff: return await handOff(arguments, task: task)
        case SimulatorToolCatalog.screenshot, SimulatorToolCatalog.snapshot, SimulatorToolCatalog.tap,
             SimulatorToolCatalog.swipe, SimulatorToolCatalog.type, SimulatorToolCatalog.press:
            return await act(tool, arguments, task: task)
        default: return .error("Unknown Yardlet tool: \(tool)")
        }
    }

    /// The task went away: its approvals go too, and a device it handed to the person is theirs no
    /// more.
    func taskRemoved(_ task: UUID) {
        approvals.taskRemoved(task)
        handoffs.end(for: task)
        snapshots[task] = nil
    }

    /// The task's turn ended: a device it handed to the person is no longer handed over, as a browser tab is not.
    func taskTurnEnded(_ task: UUID) {
        handoffs.turnEnded(for: task)
    }

    /// One of the task's Simulator tabs closed: it lets go of its device, as `simulator_detach` does.
    func tabClosed(_ tab: UUID, of task: UUID) {
        let center = center()
        guard let identity = center.detach(task, tab: tab) else { return }
        settleDetached(identity, task: task)
    }

    // MARK: - simulator_list

    private func list(for task: UUID) async -> AgentToolResult {
        let center = center()
        await center.refreshDevices()
        let devices: [ToolJSON] = center.entries(for: task).map { entry in
            var fields: [String: ToolJSON] = [
                "device": .string(entry.device.toolID),
                "platform": .string(Self.platformName(entry.device.platform)),
                "name": .string(entry.device.name),
                "os": .string(entry.device.osName),
                "state": .string(Self.stateName(entry.device.state)),
                "realDevice": .bool(entry.device.identity.kind.isPhysical),
                "attached": .bool(entry.isAttachedHere),
                "startedByYardlet": .bool(entry.isStartedByYardlet),
                "shown": .bool(entry.isShown)
            ]
            if let holder = entry.claimingTask {
                fields["usedBy"] = .string(holder == task ? "this task" : taskTitle(holder) ?? "another task")
            }
            if let original = entry.copyOf {
                fields["copyOf"] = .string(center.device(original)?.name ?? original.value)
            }
            return .object(fields)
        }
        var note = devices.isEmpty ? "No simulator or emulator is listed." : "Attach one with simulator_attach to use it."
        let missing = Self.unavailablePlatforms(center)
        if !missing.isEmpty { note += " " + missing }
        return .text(SessionToolText.json(ToolJSON.object(["devices": .array(devices), "note": .string(note)])))
    }

    // MARK: - simulator_attach

    private func attach(_ arguments: ToolJSON, task: UUID) async -> AgentToolResult {
        let center = center()
        guard let query = arguments["device"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !query.isEmpty else {
            return Self.invalid("device names the device to attach: its id or name from simulator_list.")
        }
        let device: SimulatorDevice
        switch await center.resolve(query) {
        case let .success(found): device = found
        case let .failure(refusal): return refused(refusal, task: task)
        }
        if let refusal = center.attachRefusal(device.identity, to: task, by: .agent) {
            return refused(refusal, task: task)
        }
        if let declined = await approval(of: device, for: task) { return declined }
        // The tab that has the device already, the one used last first, else an empty Simulator tab of the task, else
        // a new one beside the others: an attach never takes another device's tab.
        let open = panelTabs(task)
        let existing = center.tab(attaching: device.identity, in: task, preferring: open)
        let tab = existing ?? open.first { center.attachment(of: task, tab: $0) == nil } ?? UUID()
        let isNewTab = existing == nil && !open.contains(tab)
        switch await center.attach(device.identity, to: task, tab: tab, by: .agent) {
        case let .refused(refusal):
            return refused(refusal, task: task)
        case let .failed(failed, message):
            // A tab no panel ever showed goes with the failed start, so nothing stays attached out of sight; a tab
            // the person can see keeps the device, with Turn On.
            guard isNewTab else { return Self.didNotStart(failed, message) }
            if let detached = center.detach(task, tab: tab) { settleDetached(detached, task: task) }
            return .failure("\(failed.name) did not start: \(message). It was not attached; simulator_attach tries "
                + "again.", .unreachable, retry: .later)
        case let .attached(attachment):
            // The person closed the tab while the device started, which let go of it there.
            guard center.attachment(of: task, tab: tab) == attachment.device.identity else {
                return .failure("The person closed the Simulator tab while \(attachment.device.name) was starting, so "
                    + "it is not attached to this task.", .refused, retry: .no)
            }
            snapshots[task]?[attachment.device.identity] = nil
            let others = center.attachedDevices(of: task).filter { $0 != attachment.device.identity }
            var lines = ["Attached \(attachment.device.name) (\(attachment.device.osName)) to this task. "
                + "Its id is \(attachment.device.toolID): \(Self.ownToolsLine(attachment.device))"]
            if !others.isEmpty {
                lines.append("This task also has \(describeAttached(others)) attached: pass device to the other "
                    + "simulator tools to say which one they act on.")
            }
            switch await screen(of: attachment.device) {
            case let .success(screen):
                let units = Self.units(attachment.device.platform)
                lines.append("Its screen is \(screen.width)×\(screen.height) \(units): simulator_screenshot images are "
                    + "this size, and the x and y of simulator_tap and simulator_swipe are positions in them.")
            case let .failure(error):
                lines.append("Yardlet cannot show or drive its screen: \(error.message)")
            }
            lines.append(Self.originLine(attachment, originalName: attachment.copyOf.map {
                center.device($0)?.name ?? $0.value
            }))
            switch showPanel(task, tab) {
            case .shown: lines.append("The task's side panel shows it.")
            case .besidePersonsTab:
                lines.append("The person is using another tab of the task's side panel, so a Simulator tab was added "
                    + "beside it and the panel stays on theirs.")
            case .notShown: break
            }
            if let person = personNote(attachment.device) { lines.append(person) }
            return .text(lines.joined(separator: "\n"))
        }
    }

    // MARK: - simulator_detach

    private func detach(_ arguments: ToolJSON, task: UUID) -> AgentToolResult {
        let center = center()
        guard !center.attachedDevices(of: task).isEmpty else { return .text("This task has no attached device.") }
        if let invalid = Self.checkWithoutScreen(SimulatorToolCatalog.detach, arguments) { return invalid }
        let identity: SimulatorDeviceIdentity
        switch targetDevice(arguments, task: task) {
        case let .success(found): identity = found
        case let .failure(failure): return failure.result
        }
        let device = center.device(identity)
        let wasStarted = center.startedByYardlet[identity] != nil
        let wasCopy = center.copies[identity] != nil
        // Every tab of the task that shows it, so the task's claim goes too; the tabs stay, listing the devices.
        while let tab = center.tab(attaching: identity, in: task) { center.detach(task, tab: tab) }
        settleDetached(identity, task: task)
        var text = "Let go of \(device?.name ?? identity.value)."
        if wasCopy {
            text += " As it was this task's copy, Yardlet shuts it down and deletes it now."
        } else if wasStarted {
            text += " As Yardlet started it, it shuts down 10 minutes after no task attaches it."
        }
        let remaining = center.attachedDevices(of: task)
        if !remaining.isEmpty { text += " This task still has \(describeAttached(remaining)) attached." }
        return .text(text)
    }

    /// The task no longer attaches the device: a handoff of it ends, its snapshot goes, and its driver lets go once no
    /// task claims it.
    private func settleDetached(_ identity: SimulatorDeviceIdentity, task: UUID) {
        let center = center()
        guard !center.attachedDevices(of: task).contains(identity) else { return }
        if handoffs.handoff(for: task)?.device == identity { handoffs.end(for: task) }
        snapshots[task]?[identity] = nil
        if let device = center.device(identity), !center.claims.keys.contains(identity) {
            drivers[device.platform]?.release(device)
        }
    }

    // MARK: - The device a tool acts on

    /// Why a call has no device to act on.
    private struct NoTarget: Error {
        var result: AgentToolResult
    }

    /// The device a tool acts on: the attached device its `device` names, by id or name; without one, the task's only
    /// attached device, or with several, that of the task's Simulator tab used last.
    private func targetDevice(_ arguments: ToolJSON, task: UUID) -> Result<SimulatorDeviceIdentity, NoTarget> {
        let center = center()
        let attached = center.attachedDevices(of: task)
        let query = arguments["device"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !query.isEmpty {
            var matches = attached.filter {
                $0.value.caseInsensitiveCompare(query) == .orderedSame || center.device($0)?.adbSerial == query
            }
            if matches.isEmpty {
                matches = attached.filter { center.device($0)?.name.caseInsensitiveCompare(query) == .orderedSame }
            }
            // The original's id or name names the task's copy of it.
            if matches.isEmpty {
                matches = attached.filter { identity in
                    let original = center.original(of: identity)
                    return original != identity && (original.value.caseInsensitiveCompare(query) == .orderedSame
                        || center.device(original)?.adbSerial == query
                        || center.device(original)?.name.caseInsensitiveCompare(query) == .orderedSame)
                }
            }
            if matches.count == 1 { return .success(matches[0]) }
            if matches.count > 1 {
                return .failure(NoTarget(result: Self.invalid("More than one device attached to this task is named "
                    + "\(query): \(describeAttached(matches)). Give its id.")))
            }
            let message = attached.isEmpty ? "This task has no attached device"
                : "\(query) is not attached to this task, which has \(describeAttached(attached))"
            return .failure(NoTarget(result: .failure(message + ". Attach it with simulator_attach first.", .notFound,
                                                      retry: .withChanges,
                                                      details: ["next": .string(SimulatorToolCatalog.attach)])))
        }
        if attached.count <= 1, let only = attached.first { return .success(only) }
        if let shown = panelTabs(task).lazy.compactMap({ center.attachment(of: task, tab: $0) }).first {
            return .success(shown)
        }
        guard let first = attached.first else {
            return .failure(NoTarget(result: .failure("This task has no attached device.", .notFound,
                                                      retry: .withChanges)))
        }
        return .success(first)
    }

    /// The devices, by name and id, for a message.
    private func describeAttached(_ identities: [SimulatorDeviceIdentity]) -> String {
        identities.prefix(Self.listedDeviceLimit).map { identity in
            let device = center().device(identity)
            return "\(device?.name ?? identity.value) (id \(device?.toolID ?? identity.value))"
        }.joined(separator: ", ")
    }

    // MARK: - simulator_handoff

    /// Hands the attached device to the person and waits: for their Done or Decline in the Simulator tab's bar, for
    /// a message they send the task, for the end of the agent's turn, or for the timeout, after which the device stays
    /// theirs and a call waits again.
    private func handOff(_ arguments: ToolJSON, task: UUID) async -> AgentToolResult {
        let center = center()
        guard !center.attachedDevices(of: task).isEmpty else { return await notAttached(task) }
        if let invalid = Self.checkWithoutScreen(SimulatorToolCatalog.handoff, arguments) { return invalid }
        let identity: SimulatorDeviceIdentity
        switch targetDevice(arguments, task: task) {
        case let .success(found): identity = found
        case let .failure(failure): return failure.result
        }
        let known = center.device(identity)
            ?? SimulatorDevice(identity: identity, name: identity.value, state: .off, osName: "", osVersion: "")
        if let declined = await approval(of: known, for: task) { return declined }
        let device: SimulatorDevice
        switch await center.prepareAttachedDevice(identity, for: task) {
        case let .attached(prepared): device = prepared.device
        case let .refused(refusal): return refused(refusal, task: task)
        case let .failed(device, message): return Self.didNotStart(device, message)
        }
        let reason = String((arguments["reason"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            .prefix(500))
        let asked = Self.number(arguments["timeout"]) ?? SimulatorToolCatalog.defaultHandoffWait
        // A day at most before the conversion, which a larger number would overflow.
        let timeout = min(Duration.milliseconds(Int64((min(asked, 86_400) * 1000).rounded())), handoffWaitCeiling(task))
        let started = handoffs.handOff(device.identity, reason: reason, for: task)
        if started.isNew { handoffStarted(task, device, started.handoff) }
        center.noteToolUse(of: device.identity, for: task)
        defer { center.noteToolUse(of: device.identity, for: task) }
        let start = ContinuousClock.now
        func waited() -> String {
            BrowserAgentTools.format(Double((ContinuousClock.now - start).components.seconds)) + " seconds"
        }
        while true {
            guard let handoff = handoffs.handoff(for: task), handoff.id == started.handoff.id,
                  center.isEnabled, center.attachedDevices(of: task).contains(device.identity) else {
                // Only this call's handoff: a later call may have handed over another device meanwhile.
                if handoffs.handoff(for: task)?.id == started.handoff.id { handoffs.end(for: task) }
                return .failure("\(device.name) was let go from this task before the person answered.", .notFound,
                                retry: .withChanges, details: ["next": .string(SimulatorToolCatalog.attach)])
            }
            switch handoff.answer {
            case .done?:
                handoffs.end(for: task)
                return .text("The person said they are done on \(device.name), after \(waited()). Take a screenshot to "
                    + "see where they left it.")
            case .declined?:
                handoffs.end(for: task)
                return .text("The person declined to do this on \(device.name), after \(waited()). The device is as they "
                    + "left it.")
            case .personSentMessage?:
                handoffs.end(for: task)
                return .text("The person sent you a message instead of doing this on \(device.name), after "
                    + "\(waited()). " + PersonsMessageAnswer.followUp + " The device is as they left it.")
            case .turnEnded?:
                handoffs.end(for: task)
                return .text("The task's turn ended before the person answered; \(device.name) is no longer handed to "
                    + "them.")
            case nil:
                break
            }
            if ContinuousClock.now - start >= timeout || Task.isCancelled {
                return .text("The person has not answered after \(waited()). \(device.name) stays handed to them, with "
                    + "its bar in the Simulator tab, until they answer or your turn ends; simulator_handoff waits again.")
            }
            try? await Task.sleep(for: handoffPollInterval)
        }
    }

    // MARK: - Tools on the attached device

    private func act(_ tool: String, _ arguments: ToolJSON, task: UUID) async -> AgentToolResult {
        let center = center()
        guard !center.attachedDevices(of: task).isEmpty else { return await notAttached(task) }
        if let invalid = Self.checkWithoutScreen(tool, arguments) { return invalid }
        let identity: SimulatorDeviceIdentity
        switch targetDevice(arguments, task: task) {
        case let .success(found): identity = found
        case let .failure(failure): return failure.result
        }
        // Asked before the device is read again and started if it shut down, which `prepareAttachedDevice` does.
        let known = center.device(identity)
            ?? SimulatorDevice(identity: identity, name: identity.value, state: .off, osName: "", osVersion: "")
        if let declined = await approval(of: known, for: task) { return declined }
        let attachment: SimulatorAttachment
        switch await center.prepareAttachedDevice(identity, for: task) {
        case let .attached(prepared): attachment = prepared
        case let .refused(refusal): return refused(refusal, task: task)
        case let .failed(device, message): return Self.didNotStart(device, message)
        }
        let device = attachment.device
        guard let driver = drivers[device.platform] else { return Self.noDriver(device) }
        let screen: SimulatorToolScreen
        switch await self.screen(of: device) {
        case let .success(found): screen = found
        case let .failure(error):
            return .failure("Yardlet cannot reach \(device.name)'s screen: \(error.message)", .unreachable, retry: .later)
        }
        var result: AgentToolResult
        do {
            result = try await perform(tool, arguments, on: device, screen: screen, driver: driver, task: task)
        } catch let error as SimulatorDriveError {
            result = .failure("\(tool) did not finish on \(device.name): \(error.message)", .outcomeUnknown,
                              retry: .afterChecking)
        } catch {
            result = .failure("\(tool) did not finish on \(device.name): \(error.localizedDescription)", .outcomeUnknown,
                              retry: .afterChecking)
        }
        center.noteToolUse(of: device.identity, for: task)
        var notes: [String] = []
        if attachment.startedNow {
            notes.append("Yardlet started \(device.name) again first: it had shut down while unused.")
        }
        if let person = personNote(device) { notes.append(person) }
        if !notes.isEmpty { result.content.append(.text(notes.joined(separator: " "))) }
        return result
    }

    private func perform(_ tool: String, _ arguments: ToolJSON, on device: SimulatorDevice, screen: SimulatorToolScreen,
                         driver: any SimulatorDeviceDriving, task: UUID) async throws -> AgentToolResult {
        let units = Self.units(device.platform)
        switch tool {
        case SimulatorToolCatalog.screenshot:
            let format = SimulatorToolImageFormat(rawValue: arguments["format"]?.stringValue ?? "png") ?? .png
            let image = try await driver.screenshot(of: device, format: format)
            return AgentToolResult(content: [
                .image(data: image.data.base64EncodedString(), mimeType: "image/\(format.rawValue)"),
                .text("Screenshot of \(device.name), \(image.width)×\(image.height) \(units).")
            ])
        case SimulatorToolCatalog.snapshot:
            let tree = try await driver.snapshot(of: device)
            let scrub = self.scrub
            let rendered = SimulatorSnapshot.render(tree, screen: screen, scrub: { scrub($0) })
            snapshots[task, default: [:]][device.identity] = rendered.refs
            return .text("Snapshot of \(device.name)'s screen, \(screen.width)×\(screen.height) \(units); simulator_tap "
                + "takes a reference in place of x and y.\n" + rendered.text)
        case SimulatorToolCatalog.tap:
            var element: SimulatorSnapshot.Target?
            if let ref = arguments["ref"]?.stringValue {
                guard let refs = snapshots[task]?[device.identity] else {
                    return .failure("There is no snapshot of \(device.name) to take \(ref) from. Take one with "
                        + "simulator_snapshot.", .notFound, retry: .withChanges,
                        details: ["next": .string(SimulatorToolCatalog.snapshot)])
                }
                let name = ref.hasPrefix("@") ? ref : "@" + ref
                guard let target = refs[name] else {
                    return .failure("The latest snapshot has no \(ref): its references go up to "
                        + "@e\(refs.count). Take another snapshot if the screen changed.", .notFound,
                        retry: .withChanges, details: ["next": .string(SimulatorToolCatalog.snapshot)])
                }
                element = target
            }
            guard let x = element?.frame.midX ?? Self.number(arguments["x"]),
                  let y = element?.frame.midY ?? Self.number(arguments["y"]),
                  let point = SimulatorScreenFraction(x: x, y: y, on: screen) else {
                return Self.offScreen(screen, units: units)
            }
            let duration = Self.number(arguments["duration"])
            try driver.touch(.down, at: point, on: device)
            await sleep(duration ?? Self.tapHold)
            try driver.touch(.up, at: point, on: device)
            var place = "(\(BrowserAgentTools.format(x.rounded())), \(BrowserAgentTools.format(y.rounded())))"
            if let element { place = "the middle of \(element.name) at " + place }
            if let duration, duration > SimulatorToolCatalog.longPress {
                return .text("Long-pressed \(place) on \(device.name) for \(BrowserAgentTools.format(duration)) seconds.")
            }
            return .text("Tapped \(place) on \(device.name).")
        case SimulatorToolCatalog.swipe:
            guard let x = Self.number(arguments["x"]), let y = Self.number(arguments["y"]),
                  let x2 = Self.number(arguments["x2"]), let y2 = Self.number(arguments["y2"]),
                  let from = SimulatorScreenFraction(x: x, y: y, on: screen),
                  let to = SimulatorScreenFraction(x: x2, y: y2, on: screen) else {
                return Self.offScreen(screen, units: units)
            }
            let duration = Self.number(arguments["duration"]) ?? SimulatorToolCatalog.defaultSwipeDuration
            try await swipe(from: from, to: to, over: duration, on: device, driver: driver)
            let path = "(\(BrowserAgentTools.format(x)), \(BrowserAgentTools.format(y))) to "
                + "(\(BrowserAgentTools.format(x2)), \(BrowserAgentTools.format(y2)))"
            return .text("Swiped from \(path) on \(device.name) over \(BrowserAgentTools.format(duration)) seconds.")
        case SimulatorToolCatalog.type:
            let text = arguments["text"]?.stringValue ?? ""
            if arguments["method"]?.stringValue == "keys" {
                try await driver.typeKeys(text, on: device)
                return .text("Typed \(text.count) characters on \(device.name)'s hardware keyboard. They go in as "
                    + "written only while its keyboard is set to English; take a screenshot to check.")
            }
            guard let toolchain = center().toolchain(for: device.platform) else { return Self.noDriver(device) }
            do {
                try await driver.paste(text, on: device, with: toolchain)
            } catch let error as SimulatorDriveError {
                return .failure("Yardlet could not use \(device.name)'s clipboard, so nothing was entered: "
                    + "\(error.message). method keys types ASCII text on its hardware keyboard instead.",
                    .unreachable, retry: .withChanges)
            }
            return .text("Pasted \(text.count) characters into \(device.name)'s focused field. A field that refuses a "
                + "paste stays as it was; method keys types instead.")
        case SimulatorToolCatalog.press:
            let count = Self.integer(arguments["count"]) ?? 1
            if let name = arguments["button"]?.stringValue, let button = SimulatorToolButton(rawValue: name) {
                guard driver.buttons.contains(button) else {
                    return Self.invalid("\(device.name) has no \(name) button. \(Self.platformName(device.platform)) "
                        + "devices have \(driver.buttons.map(\.rawValue).joined(separator: ", ")).")
                }
                for _ in 0..<count { try await driver.press(button, on: device) }
                return .text("Pressed \(name)\(count > 1 ? " \(count) times" : "") on \(device.name).")
            }
            let name = arguments["key"]?.stringValue ?? ""
            guard let key = SimulatorToolKey(rawValue: name) else { return Self.invalid("Give a button or a key.") }
            for _ in 0..<count { try await driver.press(key, on: device) }
            return .text("Pressed \(name)\(count > 1 ? " \(count) times" : "") on \(device.name).")
        default:
            return .error("Unknown Yardlet tool: \(tool)")
        }
    }

    /// One finger down at `from`, moved in even steps to `to` over the duration, and lifted there.
    private func swipe(from: SimulatorScreenFraction, to: SimulatorScreenFraction, over duration: Double,
                       on device: SimulatorDevice, driver: any SimulatorDeviceDriving) async throws {
        let steps = max(1, min(Int((duration / Self.swipeStep).rounded()), 1_000))
        try driver.touch(.down, at: from, on: device)
        for step in 1...steps {
            await sleep(duration / Double(steps))
            let progress = Double(step) / Double(steps)
            let point = SimulatorScreenFraction(fractionX: from.x + (to.x - from.x) * progress,
                                                y: from.y + (to.y - from.y) * progress)
            try driver.touch(.move, at: point, on: device)
        }
        try driver.touch(.up, at: to, on: device)
    }

    // MARK: - Checks

    /// The arguments that need no screen to check: durations, counts, text, names. Positions are checked against the
    /// screen once it is known.
    static func checkWithoutScreen(_ tool: String, _ arguments: ToolJSON) -> AgentToolResult? {
        if let device = arguments["device"], device.stringValue == nil {
            return invalid("device is the id or name of a device attached to this task, from simulator_list.")
        }
        if arguments["duration"] != nil {
            guard let duration = number(arguments["duration"]),
                  (0...SimulatorToolCatalog.longestDuration).contains(duration) else {
                return invalid("duration is in seconds, from 0 to 10.")
            }
        }
        switch tool {
        case SimulatorToolCatalog.screenshot:
            if let format = arguments["format"]?.stringValue, SimulatorToolImageFormat(rawValue: format) == nil {
                return invalid("format is png or jpeg.")
            }
        case SimulatorToolCatalog.tap:
            let hasPoint = arguments["x"] != nil || arguments["y"] != nil
            if let ref = arguments["ref"] {
                guard !hasPoint else { return invalid("Give ref or x and y, not both.") }
                guard let name = ref.stringValue, !name.isEmpty else {
                    return invalid("ref is a reference from the latest simulator_snapshot, such as @e3.")
                }
            } else if number(arguments["x"]) == nil || number(arguments["y"]) == nil {
                return invalid("Give x and y, or ref: an element's reference from the latest simulator_snapshot.")
            }
        case SimulatorToolCatalog.type:
            let text = arguments["text"]?.stringValue ?? ""
            guard !text.isEmpty else { return invalid("text is empty; give the text to enter.") }
            guard text.count <= SimulatorToolCatalog.longestText else {
                return invalid("text has \(text.count) characters, and one call enters at most 1,000. Send the rest in "
                    + "another call.")
            }
            switch arguments["method"]?.stringValue {
            case nil, "paste": break
            case "keys":
                if let other = text.unicodeScalars.first(where: { !isTypableASCII($0) }) {
                    return invalid("method keys types ASCII only (letters, digits, punctuation, spaces, tabs and new "
                        + "lines), and this text has “\(Character(other))”. method paste enters any text.")
                }
            default: return invalid("method is paste or keys.")
            }
        case SimulatorToolCatalog.handoff:
            guard let reason = arguments["reason"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !reason.isEmpty else {
                return invalid("simulator_handoff needs a reason: what the person is to do on the device.")
            }
            if arguments["timeout"] != nil {
                guard let timeout = number(arguments["timeout"]), timeout >= 0 else {
                    return invalid("timeout is in seconds, 0 or more.")
                }
            }
        case SimulatorToolCatalog.press:
            let button = arguments["button"]?.stringValue
            let key = arguments["key"]?.stringValue
            guard (button == nil) != (key == nil) else {
                return invalid("Give a button or a key, not both: buttons are "
                    + "\(SimulatorToolCatalog.buttons.joined(separator: ", ")); keys are "
                    + "\(SimulatorToolCatalog.keys.joined(separator: ", ")).")
            }
            if let button, SimulatorToolButton(rawValue: button) == nil {
                return invalid("button is one of \(SimulatorToolCatalog.buttons.joined(separator: ", ")).")
            }
            if let key, SimulatorToolKey(rawValue: key) == nil {
                return invalid("key is one of \(SimulatorToolCatalog.keys.joined(separator: ", ")).")
            }
            if arguments["count"] != nil {
                guard let count = integer(arguments["count"]), (1...SimulatorToolCatalog.mostPresses).contains(count) else {
                    return invalid("count is from 1 to 50.")
                }
            }
        default:
            break
        }
        return nil
    }

    /// A character the hardware keyboard types from a US layout: printable ASCII, a tab or a new line.
    static func isTypableASCII(_ scalar: Unicode.Scalar) -> Bool {
        (0x20...0x7E).contains(scalar.value) || scalar == "\n" || scalar == "\t"
    }

    /// A number given as JSON's number or integer, or as a string of one.
    static func number(_ value: ToolJSON?) -> Double? {
        switch value {
        case let .number(number): number.isFinite ? number : nil
        case let .integer(integer): Double(integer)
        case let .string(string): Double(string.trimmingCharacters(in: .whitespaces)).flatMap { $0.isFinite ? $0 : nil }
        default: nil
        }
    }

    static func integer(_ value: ToolJSON?) -> Int? {
        guard let number = number(value), number.rounded() == number, abs(number) < 1e9 else { return nil }
        return Int(number)
    }

    // MARK: - Approval

    /// Asks the person when they have not let this task use the device yet; nil when the tool may go ahead. A task
    /// that runs without asking uses a simulator or an emulator without a card; a real device is always asked about.
    /// A copy is asked about as its original, which the person knows and allowed.
    private func approval(of device: SimulatorDevice, for task: UUID) async -> AgentToolResult? {
        let center = center()
        let identity = center.original(of: device.identity)
        if !identity.kind.isPhysical, !taskAsksPerson(task) { return nil }
        guard !approvals.isApproved(identity, for: task) else { return nil }
        let asked = center.device(identity) ?? device
        guard await askPerson(asked, task) else {
            return .failure("The person did not allow this task to use \(asked.name), so nothing was done.",
                            .refused, retry: .no)
        }
        approvals.approve(identity, for: task)
        return nil
    }

    // MARK: - Results

    private func screen(of device: SimulatorDevice) async -> Result<SimulatorToolScreen, SimulatorDriveError> {
        guard let driver = drivers[device.platform], let toolchain = center().toolchain(for: device.platform) else {
            return .failure(SimulatorDriveError(message: "this Yardlet cannot show \(Self.platformName(device.platform)) "
                + "screens"))
        }
        do {
            return .success(try await driver.prepare(device, with: toolchain))
        } catch let error as SimulatorDriveError {
            return .failure(error)
        } catch {
            return .failure(SimulatorDriveError(message: error.localizedDescription))
        }
    }

    private func personNote(_ device: SimulatorDevice) -> String? {
        guard let last = lastPersonInput(device.identity) else { return nil }
        let seconds = max(0, now().timeIntervalSince(last))
        guard seconds < Self.personUseWindow else { return nil }
        let when = seconds < 2 ? "just now" : "\(Int(seconds)) seconds ago"
        return "The person is using \(device.name) in a Simulator tab (their last input was \(when)), so your input "
            + "mixes with theirs."
    }

    private func notAttached(_ task: UUID) async -> AgentToolResult {
        let center = center()
        await center.refreshDevices()
        let entries = center.entries(for: task)
        var message = "This task has no attached device. Attach one with simulator_attach first"
        if entries.isEmpty {
            message += "; no simulator or emulator is listed."
        } else {
            let shown = entries.prefix(Self.listedDeviceLimit).map { entry in
                "\(entry.device.name) (\(entry.device.osName), \(Self.stateName(entry.device.state)), id "
                    + "\(entry.device.toolID))"
            }
            message += ": " + shown.joined(separator: "; ")
            if entries.count > Self.listedDeviceLimit {
                message += "; and \(entries.count - Self.listedDeviceLimit) more, which simulator_list lists"
            }
            message += "."
        }
        return .failure(message, .notFound, retry: .withChanges,
                        details: ["next": .string(SimulatorToolCatalog.attach)])
    }

    private func refused(_ refusal: SimulatorRefusal, task: UUID) -> AgentToolResult {
        let free = refusal.freeRunningDevices.prefix(Self.listedDeviceLimit).map { "\($0.name) (id \($0.toolID))" }
        let freeLine = free.isEmpty ? "" : " Devices that are on and free: \(free.joined(separator: ", "))."
        switch refusal.reason {
        case .disabled:
            return Self.featureOff
        case let .unknownDevice(query):
            return .failure("No listed device has the id or name \(query). simulator_list lists them.\(freeLine)",
                            .notFound, retry: .withChanges)
        case let .ambiguousDevice(query, matches):
            let named = matches.prefix(Self.listedDeviceLimit).map {
                "\($0.name) (\($0.osName), id \($0.toolID))"
            }
            return .failure("More than one device is named \(query): \(named.joined(separator: "; ")). Give its id.",
                            .invalidArguments, retry: .withChanges,
                            details: ["devices": .array(matches.map { .string($0.toolID) })])
        case let .unavailable(platform, availability):
            return .failure("\(Self.platformName(platform)) devices cannot be used on this computer: "
                + "\(Self.describe(availability)).", .refused, retry: .no)
        case let .claimedByAnotherTask(holder):
            let title = taskTitle(holder).map { "the task “\($0)”" } ?? "another task"
            return .failure("The agent of \(title) uses this device now, and one task's agent at a time may. The person "
                + "can give it to this task from the Simulator tab's device menu.\(freeLine)", .refused, retry: .later)
        case let .startLimit(limit):
            return .failure("Yardlet already runs \(limit) devices it started for agents, and an agent starts no more. "
                + "Attach a device that is on, or detach one this or another task no longer needs.\(freeLine)",
                            .refused, retry: .withChanges)
        case .notAttached:
            return .failure("This task has no attached device. Attach one with simulator_attach first.", .notFound,
                            retry: .withChanges, details: ["next": .string(SimulatorToolCatalog.attach)])
        case let .copyFailed(message):
            return .failure("Another task uses this device, and Yardlet could not make this task a copy of it: "
                + "\(message).\(freeLine)", .unreachable, retry: .later)
        }
    }

    private static func didNotStart(_ device: SimulatorDevice, _ message: String) -> AgentToolResult {
        .failure("\(device.name) is attached to this task, but it did not start: \(message). The next simulator tool "
            + "tries again.", .unreachable, retry: .later)
    }

    private static func noDriver(_ device: SimulatorDevice) -> AgentToolResult {
        .failure("This Yardlet cannot drive \(platformName(device.platform)) devices yet; \(device.name) stays attached "
            + "for your own tools.", .refused, retry: .no)
    }

    private static func offScreen(_ screen: SimulatorToolScreen, units: String) -> AgentToolResult {
        .failure("Positions must be on the screen: x from 0 to \(screen.width) and y from 0 to \(screen.height), in "
            + "\(units) of the last simulator_screenshot image.", .invalidArguments, retry: .withChanges,
            details: ["width": .integer(Int64(screen.width)), "height": .integer(Int64(screen.height))])
    }

    private static func invalid(_ message: String) -> AgentToolResult {
        .failure(message, .invalidArguments, retry: .withChanges)
    }

    static let featureOff = AgentToolResult.failure(
        "The Simulator feature is off in Yardlet's settings. The person can turn it on in Settings → General → "
            + "Simulator.", .refused, retry: .no)

    static func ownToolsLine(_ device: SimulatorDevice) -> String {
        switch device.platform {
        case .iOS:
            "pass it to your own build and install tools (xcrun simctl install \(device.toolID) <app>, "
                + "xcrun simctl launch \(device.toolID) <bundle id>, or a build tool's simulator id)."
        case .android:
            "pass it to your own build and install tools (adb -s \(device.toolID) install <apk>)."
        }
    }

    /// Where the attached device came from, and what that means for the agent.
    private static func originLine(_ attachment: SimulatorAttachment, originalName: String? = nil) -> String {
        if let originalName {
            return "Another task uses \(originalName), so Yardlet made this task a separate copy of it: the same model and "
                + "OS, started fresh without the original's apps and data. Install what you need on it; Yardlet deletes "
                + "the copy when this task lets go of it."
        }
        if attachment.isStartedByYardlet { return startedByYardletLine(startedNow: attachment.startedNow) }
        if attachment.device.identity.kind.isPhysical {
            return "It is a real Android device: the person's own accounts may be signed in on it, and Yardlet never "
                + "turns it on or off."
        }
        return "It was started outside Yardlet, so another app or tool may be using it."
    }

    static func startedByYardletLine(startedNow: Bool) -> String {
        (startedNow ? "Yardlet started it for this call" : "Yardlet started it")
            + ", and shuts it down when it goes unused: 30 minutes after the last turn of the tasks that attach it, or "
            + "10 minutes after none does."
    }

    static func units(_ platform: SimulatorPlatform) -> String {
        platform == .iOS ? "points" : "dp"
    }

    static func platformName(_ platform: SimulatorPlatform) -> String {
        platform == .iOS ? "iOS" : "Android"
    }

    static func stateName(_ state: SimulatorDeviceState) -> String {
        switch state {
        case .on: "on"
        case .off: "off"
        case .booting: "booting"
        case .shuttingDown: "shutting down"
        }
    }

    static func describe(_ availability: SimulatorAvailability) -> String {
        switch availability {
        case .available: "available"
        case .xcodeMissing: "Xcode is not installed"
        case .xcodeNotSetUp: "Xcode has not finished its first launch"
        case .runtimeMissing: "no iOS simulator runtime is installed"
        case let .xcodeNotSupportedYet(version): "Yardlet cannot show the screens of Xcode \(version ?? "this version") yet"
        case .sdkMissing: "no Android SDK with adb and the emulator is installed"
        }
    }

    /// What keeps a platform's devices out of the list, for the person to fix.
    private static func unavailablePlatforms(_ center: SimulatorCenter) -> String {
        SimulatorPlatform.allCases.compactMap { platform -> String? in
            guard let check = center.checks[platform], !check.availability.listsDevices else { return nil }
            return "\(platformName(platform)): \(describe(check.availability))."
        }.joined(separator: " ")
    }
}
