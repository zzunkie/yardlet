import Foundation
import Observation

enum SimulatorRequester: Sendable {
    case person
    case agent
}

protocol SimulatorClock: Sendable {
    var now: Date { get }
    func sleep(until deadline: Date) async throws
}

struct LiveSimulatorClock: SimulatorClock {
    var now: Date { Date() }

    func sleep(until deadline: Date) async throws {
        let seconds = deadline.timeIntervalSinceNow
        guard seconds > 0 else { return }
        try await Task.sleep(for: .milliseconds(Int64((seconds * 1000).rounded(.up))))
    }
}

@MainActor
protocol SimulatorAttachmentStore: AnyObject {
    func simulatorAttachments(of task: UUID) -> [UUID: SimulatorDeviceIdentity]
    func setSimulatorAttachment(_ device: SimulatorDeviceIdentity?, of task: UUID, tab: UUID)
    func tasksAttaching(_ device: SimulatorDeviceIdentity) -> Set<UUID>
}

@MainActor
final class InMemorySimulatorAttachments: SimulatorAttachmentStore {
    var attachments: [UUID: [UUID: SimulatorDeviceIdentity]] = [:]

    func simulatorAttachments(of task: UUID) -> [UUID: SimulatorDeviceIdentity] { attachments[task] ?? [:] }
    func setSimulatorAttachment(_ device: SimulatorDeviceIdentity?, of task: UUID, tab: UUID) {
        attachments[task, default: [:]][tab] = device
        if attachments[task]?.isEmpty == true { attachments[task] = nil }
    }
    func tasksAttaching(_ device: SimulatorDeviceIdentity) -> Set<UUID> {
        Set(attachments.filter { $0.value.values.contains(device) }.map(\.key))
    }
}

struct SimulatorTabSlot: Hashable, Sendable {
    var task: UUID
    var tab: UUID
}

struct SimulatorListEntry: Equatable, Sendable {
    var device: SimulatorDevice
    var isAttachedHere: Bool
    var claimingTask: UUID?
    var isStartedByYardlet: Bool
    var isShown: Bool
    var copyOf: SimulatorDeviceIdentity? = nil
}

struct SimulatorAttachment: Equatable, Sendable {
    var device: SimulatorDevice
    var isClaimed: Bool
    var claimingTask: UUID?
    var startedNow: Bool
    var isStartedByYardlet: Bool
    var copyOf: SimulatorDeviceIdentity? = nil
}

struct SimulatorRefusal: Error, Equatable, Sendable {
    enum Reason: Equatable, Sendable {
        case disabled
        case unknownDevice(String)
        case ambiguousDevice(String, matches: [SimulatorDevice])
        case unavailable(SimulatorPlatform, SimulatorAvailability)
        case claimedByAnotherTask(UUID)
        case startLimit(Int)
        case notAttached
        case copyFailed(String)
    }

    var reason: Reason
    var freeRunningDevices: [SimulatorDevice]
}

enum SimulatorAttachResult: Equatable, Sendable {
    case attached(SimulatorAttachment)
    case refused(SimulatorRefusal)
    case failed(SimulatorDevice, message: String)
}

@MainActor @Observable
final class SimulatorCenter {
    static let agentStartLimit = 2
    static let unattachedStopDelay: TimeInterval = 10 * 60
    static let idleStopDelay: TimeInterval = 30 * 60

    private(set) var isEnabled = false
    private(set) var checks: [SimulatorPlatform: SimulatorPlatformCheck] = [:]
    private(set) var devices: [SimulatorDevice] = []
    private(set) var claims: [SimulatorDeviceIdentity: UUID] = [:]
    private(set) var startedByYardlet: [SimulatorDeviceIdentity: SimulatorBootRecordEntry] = [:]
    private(set) var transitions: [SimulatorDeviceIdentity: SimulatorDeviceState] = [:]
    private(set) var copies: [SimulatorDeviceIdentity: SimulatorCopyRecordEntry] = [:]

    @ObservationIgnored var isTurnRunning: @MainActor (UUID) -> Bool = { _ in false }
    @ObservationIgnored var onOffersDevicesChanged: @MainActor () -> Void = {}
    @ObservationIgnored var attachmentStore: any SimulatorAttachmentStore

    @ObservationIgnored private let backends: [SimulatorPlatform: any SimulatorBackend]
    @ObservationIgnored private let record: any SimulatorBootRecordStore
    @ObservationIgnored private let clock: any SimulatorClock
    @ObservationIgnored private var attachments: [UUID: [UUID: SimulatorDeviceIdentity]] = [:]
    @ObservationIgnored private var attachmentsRead: Set<UUID> = []
    @ObservationIgnored private var shownPanels: [SimulatorTabSlot: Int] = [:]
    @ObservationIgnored private var lastUse: [SimulatorDeviceIdentity: Date] = [:]
    @ObservationIgnored private var boots: [SimulatorDeviceIdentity: Task<Result<Bool, SimulatorCommandError>, Never>] = [:]
    @ObservationIgnored private var stopping: Set<SimulatorDeviceIdentity> = []
    @ObservationIgnored private var idleCheck: Task<Void, Never>?
    @ObservationIgnored private var unsupportedToolchain: SimulatorToolchain?
    @ObservationIgnored private var personInput: [SimulatorDeviceIdentity: Date] = [:]
    @ObservationIgnored private var copying: [CopyKey: Task<Result<SimulatorDevice, SimulatorCommandError>, Never>] = [:]
    @ObservationIgnored private var deletingCopies: [SimulatorDeviceIdentity: Task<Void, Never>] = [:]
    @ObservationIgnored private var tabGenerations: [SimulatorTabSlot: Int] = [:]
    @ObservationIgnored private var removedTasks: Set<UUID> = []
    @ObservationIgnored private var isQuitting = false

    private struct CopyKey: Hashable {
        var task: UUID
        var original: SimulatorDeviceIdentity
    }

    init(backends: [any SimulatorBackend] = [],
         record: any SimulatorBootRecordStore = InMemorySimulatorBootRecord(),
         attachments: any SimulatorAttachmentStore = InMemorySimulatorAttachments(),
         clock: any SimulatorClock = LiveSimulatorClock()) {
        self.backends = Dictionary(backends.map { ($0.platform, $0) }, uniquingKeysWith: { first, _ in first })
        self.record = record
        attachmentStore = attachments
        self.clock = clock
    }

    var offersDevices: Bool {
        isEnabled && checks.values.contains { $0.availability.listsDevices }
    }

    func setEnabled(_ enabled: Bool) async {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        if enabled {
            await refreshChecks()
            for entry in record.load() { startedByYardlet[entry.device] = entry }
            await recoverCopies()
            await recoverStartedDevices()
            await refreshDevices()
        } else {
            await stopEveryStartedDevice()
            await deleteEveryCopy()
            idleCheck?.cancel()
            idleCheck = nil
            claims = [:]
            shownPanels = [:]
            devices = []
            let offered = offersDevices
            checks = [:]
            if offered { onOffersDevicesChanged() }
        }
    }

    func stopForQuit() async {
        isQuitting = true
        idleCheck?.cancel()
        idleCheck = nil
        await stopEveryStartedDevice()
        await deleteEveryCopy()
    }

    func refreshChecks() async {
        guard isEnabled else { return }
        var found: [SimulatorPlatform: SimulatorPlatformCheck] = [:]
        for (platform, backend) in backends {
            var check = await backend.check()
            if check.availability == .available, let unsupportedToolchain, check.toolchain == unsupportedToolchain {
                check.availability = .xcodeNotSupportedYet(xcodeVersion: unsupportedToolchain.version)
            }
            found[platform] = check
        }
        guard isEnabled else { return }
        guard found != checks else { return }
        let offered = offersDevices
        checks = found
        if offersDevices != offered { onOffersDevicesChanged() }
    }

    func toolchain(for platform: SimulatorPlatform) -> SimulatorToolchain? {
        checks[platform].flatMap { $0.availability.listsDevices ? $0.toolchain : nil }
    }

    func markNotSupportedYet(_ toolchain: SimulatorToolchain) {
        unsupportedToolchain = toolchain
        guard var check = checks[.iOS], check.toolchain == toolchain, check.availability == .available else { return }
        check.availability = .xcodeNotSupportedYet(xcodeVersion: toolchain.version)
        checks[.iOS] = check
    }

    func refreshDevices() async {
        guard isEnabled else { return }
        var listed: [SimulatorDevice] = []
        for platform in SimulatorPlatform.allCases {
            guard let backend = backends[platform], let toolchain = toolchain(for: platform) else { continue }
            do {
                listed += try await backend.devices(with: toolchain)
            } catch {
                listed += devices.filter { $0.platform == platform }
            }
        }
        guard isEnabled else { return }
        let ordered = SimulatorDeviceOrder.sorted(listed)
        if ordered != devices { devices = ordered }
        let stoppedElsewhere = startedByYardlet.keys.filter { identity in
            boots[identity] == nil && transitions[identity] == nil && !stopping.contains(identity)
                && device(identity).map { $0.state == .off } ?? true
        }
        if !stoppedElsewhere.isEmpty {
            stoppedElsewhere.forEach(forget)
            saveRecord()
            rescheduleIdleCheck()
        }
    }

    func device(_ identity: SimulatorDeviceIdentity) -> SimulatorDevice? {
        devices.first { $0.identity == identity }
    }

    func state(of identity: SimulatorDeviceIdentity) -> SimulatorDeviceState {
        transitions[identity] ?? device(identity)?.state ?? .off
    }

    func entries(for task: UUID, tab: UUID? = nil) -> [SimulatorListEntry] {
        let attached = tab.map { Set(attachment(of: task, tab: $0).map { [$0] } ?? []) }
            ?? Set(attachments(of: task).values)
        let shown = Set(shownPanels.compactMap { $0.value > 0 ? attachments[$0.key.task]?[$0.key.tab] : nil })
        let ownCopies = Set(attachments(of: task).values).filter { copies[$0] != nil }
        return devices.filter { copies[$0.identity] == nil || ownCopies.contains($0.identity) }.map { device in
            var device = device
            device.state = state(of: device.identity)
            return SimulatorListEntry(device: device, isAttachedHere: attached.contains(device.identity),
                                      claimingTask: claims[device.identity],
                                      isStartedByYardlet: startedByYardlet[device.identity] != nil,
                                      isShown: shown.contains(device.identity),
                                      copyOf: copies[device.identity]?.source)
        }
    }

    func devices(named query: String) -> [SimulatorDevice] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        let byID = devices.filter {
            $0.identity.value.caseInsensitiveCompare(query) == .orderedSame || $0.adbSerial == query
        }
        if !byID.isEmpty { return byID }
        let byName = devices.filter {
            copies[$0.identity] == nil && $0.name.caseInsensitiveCompare(query) == .orderedSame
        }
        let running = byName.filter { state(of: $0.identity).isRunning }
        return byName.count > 1 && running.count == 1 ? running : byName
    }

    func attachments(of task: UUID) -> [UUID: SimulatorDeviceIdentity] {
        if attachmentsRead.contains(task) { return attachments[task] ?? [:] }
        attachmentsRead.insert(task)
        let saved = attachmentStore.simulatorAttachments(of: task)
        attachments[task] = saved.isEmpty ? nil : saved
        return saved
    }

    func attachment(of task: UUID, tab: UUID) -> SimulatorDeviceIdentity? {
        attachments(of: task)[tab]
    }

    func attachedDevices(of task: UUID) -> [SimulatorDeviceIdentity] {
        Set(attachments(of: task).values).sorted { $0.value < $1.value }
    }

    func tab(attaching identity: SimulatorDeviceIdentity, in task: UUID, preferring: [UUID] = []) -> UUID? {
        let attached = attachments(of: task)
        for exact in [true, false] {
            let tabs = attached.filter { exact ? $0.value == identity : copies[$0.value]?.source == identity }.keys
            if let tab = preferring.first(where: tabs.contains) ?? tabs.min(by: { $0.uuidString < $1.uuidString }) {
                return tab
            }
        }
        return nil
    }

    func resolve(_ query: String) async -> Result<SimulatorDevice, SimulatorRefusal> {
        guard isEnabled else { return .failure(refusal(.disabled)) }
        await refreshDevices()
        let matches = devices(named: query)
        guard let device = matches.first else { return .failure(refusal(.unknownDevice(query))) }
        guard matches.count == 1 else { return .failure(refusal(.ambiguousDevice(query, matches: matches))) }
        return .success(device)
    }

    func attach(_ query: String, to task: UUID, tab: UUID, by requester: SimulatorRequester) async -> SimulatorAttachResult {
        switch await resolve(query) {
        case let .success(device): await attach(device.identity, to: task, tab: tab, by: requester)
        case let .failure(refusal): .refused(refusal)
        }
    }

    func attachRefusal(_ identity: SimulatorDeviceIdentity, to task: UUID,
                       by requester: SimulatorRequester) -> SimulatorRefusal? {
        guard isEnabled else { return refusal(.disabled) }
        guard let device = device(identity) else { return refusal(.unknownDevice(identity.value)) }
        let platform = device.platform
        guard backends[platform] != nil, toolchain(for: platform) != nil else {
            let missing: SimulatorAvailability = platform == .iOS ? .xcodeMissing : .sdkMissing
            return refusal(.unavailable(platform, checks[platform]?.availability ?? missing))
        }
        guard requester == .agent else { return nil }
        var target = identity
        if let holder = claims[identity], holder != task {
            guard !identity.kind.isPhysical else { return refusal(.claimedByAnotherTask(holder), excluding: identity) }
            let original = original(of: identity)
            guard let own = ownCopy(of: original, in: task) else {
                return startedCount >= Self.agentStartLimit
                    ? refusal(.startLimit(Self.agentStartLimit), excluding: identity) : nil
            }
            target = own
        }
        if !state(of: target).isRunning, startedCount >= Self.agentStartLimit {
            return refusal(.startLimit(Self.agentStartLimit), excluding: target)
        }
        return nil
    }

    func original(of identity: SimulatorDeviceIdentity) -> SimulatorDeviceIdentity {
        copies[identity]?.source ?? identity
    }

    func attachesCopy(_ identity: SimulatorDeviceIdentity, for task: UUID) -> Bool {
        guard !identity.kind.isPhysical, let holder = claims[identity] else { return false }
        return holder != task
    }

    func attach(_ identity: SimulatorDeviceIdentity, to task: UUID, tab: UUID,
                by requester: SimulatorRequester) async -> SimulatorAttachResult {
        if let refusal = attachRefusal(identity, to: task, by: requester) { return .refused(refusal) }
        var identity = identity
        if attachesCopy(identity, for: task) {
            let slot = SimulatorTabSlot(task: task, tab: tab)
            let generation = tabGenerations[slot, default: 0]
            switch await copy(of: original(of: identity), for: task) {
            case let .success(copy):
                guard tabGenerations[slot, default: 0] == generation, !removedTasks.contains(task), isEnabled,
                      !isQuitting, copies[copy] != nil, deletingCopies[copy] == nil else {
                    await deleteCopy(copy)
                    return .refused(refusal(.copyFailed("the Simulator tab closed while the copy was made"),
                                            excluding: identity))
                }
                identity = copy
            case let .failure(error): return .refused(refusal(.copyFailed(error.message), excluding: identity))
            }
        }
        guard let device = device(identity), let backend = backends[device.platform],
              let toolchain = toolchain(for: device.platform) else { return .refused(refusal(.unknownDevice(identity.value))) }
        let holder = claims[identity]
        let needsStart = !state(of: identity).isRunning

        if let previous = attachment(of: task, tab: tab), previous != identity { letGo(of: previous, by: task, tab: tab) }
        if attachments[task]?[tab] != identity {
            attachments[task, default: [:]][tab] = identity
            attachmentStore.setSimulatorAttachment(identity, of: task, tab: tab)
        }
        if holder == nil { claims[identity] = task }
        noteUse(identity)

        var startedNow = false
        if needsStart || boots[identity] != nil {
            switch await start(device, backend: backend, toolchain: toolchain) {
            case let .success(started):
                startedNow = started
            case let .failure(error):
                return .failed(self.device(identity) ?? device, message: error.message)
            }
        }
        rescheduleIdleCheck()
        var current = self.device(identity) ?? device
        current.state = state(of: identity)
        let claimant = claims[identity]
        return .attached(SimulatorAttachment(device: current, isClaimed: claimant == task,
                                             claimingTask: claimant == task ? nil : claimant, startedNow: startedNow,
                                             isStartedByYardlet: startedByYardlet[identity] != nil,
                                             copyOf: copies[identity]?.source))
    }

    func prepareAttachedDevice(_ identity: SimulatorDeviceIdentity, for task: UUID) async -> SimulatorAttachResult {
        guard isEnabled else { return .refused(refusal(.disabled)) }
        guard let tab = tab(attaching: identity, in: task) else { return .refused(refusal(.notAttached)) }
        await refreshDevices()
        return await attach(identity, to: task, tab: tab, by: .agent)
    }

    @discardableResult
    func claim(for task: UUID, tab: UUID) -> UUID? {
        guard let identity = attachment(of: task, tab: tab) else { return nil }
        let previous = claims[identity]
        claims[identity] = task
        noteUse(identity)
        return previous == task ? nil : previous
    }

    @discardableResult
    func detach(_ task: UUID, tab: UUID) -> SimulatorDeviceIdentity? {
        tabGenerations[SimulatorTabSlot(task: task, tab: tab), default: 0] += 1
        guard let identity = attachment(of: task, tab: tab) else { return nil }
        letGo(of: identity, by: task, tab: tab)
        attachmentStore.setSimulatorAttachment(nil, of: task, tab: tab)
        rescheduleIdleCheck()
        return identity
    }

    func taskRemoved(_ task: UUID) {
        removedTasks.insert(task)
        for (tab, identity) in attachments[task] ?? [:] { letGo(of: identity, by: task, tab: tab) }
        attachmentsRead.insert(task)
        shownPanels = shownPanels.filter { $0.key.task != task }
        rescheduleIdleCheck()
    }

    func panelAppeared(for task: UUID, tab: UUID) {
        shownPanels[SimulatorTabSlot(task: task, tab: tab), default: 0] += 1
        guard let identity = attachment(of: task, tab: tab) else { return }
        if claims[identity] == nil { claims[identity] = task }
        noteUse(identity)
        rescheduleIdleCheck()
    }

    func panelDisappeared(for task: UUID, tab: UUID) {
        let slot = SimulatorTabSlot(task: task, tab: tab)
        guard let count = shownPanels[slot] else { return }
        shownPanels[slot] = count > 1 ? count - 1 : nil
        guard count == 1, let identity = attachments[task]?[tab] else { return }
        noteUse(identity)
        rescheduleIdleCheck()
    }

    func notePersonInput(on identity: SimulatorDeviceIdentity) {
        personInput[identity] = clock.now
    }

    func lastPersonInput(on identity: SimulatorDeviceIdentity) -> Date? {
        personInput[identity]
    }

    func noteToolUse(of identity: SimulatorDeviceIdentity, for task: UUID) {
        guard attachments[task]?.values.contains(identity) == true else { return }
        noteUse(identity)
    }

    func taskStatusChanged(_ task: UUID) {
        let started = Set((attachments[task] ?? [:]).values).filter { startedByYardlet[$0] != nil }
        guard !started.isEmpty else { return }
        if !isTurnRunning(task) { started.forEach(noteUse) }
        rescheduleIdleCheck()
    }

    @discardableResult
    func stopStartedDevice(_ identity: SimulatorDeviceIdentity) async -> Bool {
        let stopped = await stop(identity)
        rescheduleIdleCheck()
        return stopped
    }

    func stopDeadline(for identity: SimulatorDeviceIdentity) -> Date? {
        guard let entry = startedByYardlet[identity], boots[identity] == nil, transitions[identity] == nil
        else { return nil }
        let attachers = attachments.compactMap { $0.value.values.contains(identity) ? $0.key : nil }
        let shown = shownPanels.contains { $0.value > 0 && attachments[$0.key.task]?[$0.key.tab] == identity }
        if shown || attachers.contains(where: isTurnRunning) { return nil }
        let since = lastUse[identity] ?? entry.bootedAt
        return since.addingTimeInterval(attachers.isEmpty ? Self.unattachedStopDelay : Self.idleStopDelay)
    }

    func stopIdleDevices() async {
        idleCheck = nil
        let now = clock.now
        for identity in Array(startedByYardlet.keys) {
            guard let deadline = stopDeadline(for: identity), deadline <= now else { continue }
            await stop(identity) { [weak self] in
                self?.stopDeadline(for: identity).map { $0 <= now } ?? false
            }
        }
        rescheduleIdleCheck()
    }

    private var startedCount: Int { Set(startedByYardlet.keys).union(boots.keys).count + copying.count }

    private func refusal(_ reason: SimulatorRefusal.Reason,
                         excluding identity: SimulatorDeviceIdentity? = nil) -> SimulatorRefusal {
        let free = devices.filter {
            $0.identity != identity && state(of: $0.identity) == .on && claims[$0.identity] == nil
                && copies[$0.identity] == nil
        }
        return SimulatorRefusal(reason: reason, freeRunningDevices: free)
    }

    private func letGo(of identity: SimulatorDeviceIdentity, by task: UUID, tab: UUID) {
        if attachments[task]?[tab] == identity { attachments[task]?[tab] = nil }
        if attachments[task]?.isEmpty == true { attachments[task] = nil }
        attachmentsRead.insert(task)
        if claims[identity] == task, attachments[task]?.values.contains(identity) != true { claims[identity] = nil }
        noteUse(identity)
        if copies[identity] != nil, !isAttachedAnywhere(identity) {
            Task { @MainActor [weak self] in await self?.deleteCopy(identity) }
        }
    }

    private func isAttachedAnywhere(_ identity: SimulatorDeviceIdentity) -> Bool {
        attachments.values.contains { $0.values.contains(identity) }
    }

    private func ownCopy(of original: SimulatorDeviceIdentity, in task: UUID) -> SimulatorDeviceIdentity? {
        attachments(of: task).values.filter { copies[$0]?.source == original && deletingCopies[$0] == nil }
            .min { $0.value < $1.value }
    }

    private func copy(of original: SimulatorDeviceIdentity,
                      for task: UUID) async -> Result<SimulatorDeviceIdentity, SimulatorCommandError> {
        if let own = ownCopy(of: original, in: task) { return .success(own) }
        let key = CopyKey(task: task, original: original)
        if let making = copying[key] { return await making.value.map(\.identity) }
        guard let device = device(original), let backend = backends[device.platform],
              let toolchain = toolchain(for: device.platform) else {
            return .failure(SimulatorCommandError(message: "\(original.value) is not listed"))
        }
        let making = Task { @MainActor [weak self] () -> Result<SimulatorDevice, SimulatorCommandError> in
            do {
                let copy = try await backend.makeCopy(of: device, with: toolchain)
                guard let self, self.isEnabled, !self.isQuitting else {
                    try? await backend.deleteCopy(copy.identity, with: toolchain)
                    return .failure(SimulatorCommandError(message: "the Simulator switch turned off"))
                }
                self.copies[copy.identity] = SimulatorCopyRecordEntry(device: copy.identity, source: original,
                                                                      madeAt: self.clock.now)
                self.saveCopies()
                return .success(copy)
            } catch let error as SimulatorCommandError {
                return .failure(error)
            } catch {
                return .failure(SimulatorCommandError(message: String(describing: error)))
            }
        }
        copying[key] = making
        let result = await making.value
        copying[key] = nil
        guard case let .success(copy) = result else { return result.map(\.identity) }
        await refreshDevices()
        if self.device(copy.identity) == nil { devices = SimulatorDeviceOrder.sorted(devices + [copy]) }
        return .success(copy.identity)
    }

    private func deleteCopy(_ identity: SimulatorDeviceIdentity) async {
        if let deleting = deletingCopies[identity] { return await deleting.value }
        guard copies[identity] != nil, !isAttachedAnywhere(identity),
              let backend = backends[identity.kind.platform],
              let toolchain = checks[identity.kind.platform]?.toolchain else { return }
        let deletion = Task { @MainActor [weak self] () -> Void in
            guard let self else { return }
            defer { self.deletingCopies[identity] = nil }
            await self.performDeletion(of: identity, backend: backend, toolchain: toolchain)
        }
        deletingCopies[identity] = deletion
        await deletion.value
    }

    private func performDeletion(of identity: SimulatorDeviceIdentity, backend: any SimulatorBackend,
                                 toolchain: SimulatorToolchain) async {
        if state(of: identity).isRunning { transitions[identity] = .shuttingDown }
        do {
            try await backend.deleteCopy(identity, with: toolchain)
        } catch {
            if boots[identity] == nil { transitions[identity] = nil }
            return
        }
        if boots[identity] == nil { transitions[identity] = nil }
        copies[identity] = nil
        claims[identity] = nil
        let wasStarted = startedByYardlet[identity] != nil
        forget(identity)
        if wasStarted { saveRecord() }
        saveCopies()
        if isEnabled { await refreshDevices() }
        rescheduleIdleCheck()
    }

    private func deleteEveryCopy() async {
        for making in Array(copying.values) { _ = await making.value }
        for (copy, entry) in copies { replaceAttachments(of: copy, with: entry.source) }
        let identities = Set(copies.keys).union(deletingCopies.keys)
        let deletions = identities.map { identity in
            Task { @MainActor [weak self] in await self?.deleteCopy(identity) }
        }
        for deletion in deletions { await deletion.value }
    }

    private func recoverCopies() async {
        let entries = record.loadCopies()
        guard !entries.isEmpty else { return }
        for entry in entries {
            copies[entry.device] = entry
            replaceAttachments(of: entry.device, with: entry.source)
        }
        for entry in entries { await deleteCopy(entry.device) }
    }

    private func replaceAttachments(of copy: SimulatorDeviceIdentity, with original: SimulatorDeviceIdentity) {
        let tasks = attachmentStore.tasksAttaching(copy).union(attachments.filter { $0.value.values.contains(copy) }.keys)
        for task in tasks {
            for (tab, identity) in attachments(of: task) where identity == copy {
                attachments[task]?[tab] = original
                attachmentStore.setSimulatorAttachment(original, of: task, tab: tab)
            }
        }
        claims[copy] = nil
    }

    private func saveCopies() {
        record.saveCopies(copies.values.sorted { $0.madeAt < $1.madeAt })
    }

    private func noteUse(_ identity: SimulatorDeviceIdentity) {
        guard startedByYardlet[identity] != nil else { return }
        lastUse[identity] = clock.now
    }

    private func start(_ device: SimulatorDevice, backend: any SimulatorBackend,
                       toolchain: SimulatorToolchain) async -> Result<Bool, SimulatorCommandError> {
        let identity = device.identity
        if let boot = boots[identity] { return await boot.value }
        let isCopy = copies[identity] != nil
        let boot = Task { @MainActor [weak self] () -> Result<Bool, SimulatorCommandError> in
            do {
                let start = try await backend.boot(device, with: toolchain)
                if start == .started {
                    if let boot = await backend.bootIdentity(of: identity, with: toolchain), let self,
                       !isCopy || (self.copies[identity] != nil && self.deletingCopies[identity] == nil) {
                        self.recordStart(identity, boot: boot)
                    }
                }
                try await backend.waitUntilReady(device, with: toolchain)
                return .success(start == .started)
            } catch let error as SimulatorCommandError {
                return .failure(error)
            } catch {
                return .failure(SimulatorCommandError(message: String(describing: error)))
            }
        }
        boots[identity] = boot
        transitions[identity] = .booting
        let result = await boot.value
        boots[identity] = nil
        transitions[identity] = nil
        if isCopy, !isAttachedAnywhere(identity) {
            if let deleting = deletingCopies[identity] { await deleting.value }
            if copies[identity] != nil {
                await deleteCopy(identity)
            } else {
                try? await backend.deleteCopy(identity, with: toolchain)
                if startedByYardlet[identity] != nil {
                    forget(identity)
                    saveRecord()
                }
            }
        }
        if isEnabled { await refreshDevices() }
        return result
    }

    private func recordStart(_ identity: SimulatorDeviceIdentity, boot: SimulatorBootIdentity) {
        startedByYardlet[identity] = SimulatorBootRecordEntry(device: identity, boot: boot, bootedAt: clock.now)
        lastUse[identity] = clock.now
        adoptSavedAttachments(of: identity)
        saveRecord()
    }

    private func adoptSavedAttachments(of identity: SimulatorDeviceIdentity) {
        for task in attachmentStore.tasksAttaching(identity) where !attachmentsRead.contains(task) {
            _ = attachments(of: task)
        }
    }

    @discardableResult
    private func stop(_ identity: SimulatorDeviceIdentity,
                      stillWanted: @MainActor () -> Bool = { true }) async -> Bool {
        guard let entry = startedByYardlet[identity], !stopping.contains(identity),
              let backend = backends[identity.kind.platform],
              let toolchain = checks[identity.kind.platform]?.toolchain else { return false }
        stopping.insert(identity)
        defer { stopping.remove(identity) }
        let device = device(identity) ?? SimulatorDevice(identity: identity, name: identity.value, state: .on,
                                                         osName: "", osVersion: "")
        let running = await backend.bootIdentity(of: identity, with: toolchain)
        guard running.map(entry.boot.isSameBoot) ?? false else {
            forget(identity)
            saveRecord()
            return false
        }
        guard stillWanted(), startedByYardlet[identity] != nil else { return false }
        transitions[identity] = .shuttingDown
        do {
            try await backend.shutDown(device, with: toolchain)
        } catch {
            transitions[identity] = nil
            lastUse[identity] = clock.now
            return false
        }
        transitions[identity] = nil
        forget(identity)
        saveRecord()
        await refreshDevices()
        return true
    }

    private func stopEveryStartedDevice() async {
        let stops = startedByYardlet.keys.map { identity in
            Task { @MainActor [weak self] in _ = await self?.stop(identity) }
        }
        for stop in stops { await stop.value }
    }

    private func recoverStartedDevices() async {
        let entries = record.load()
        guard !entries.isEmpty else { return }
        for entry in entries { startedByYardlet[entry.device] = entry }
        for entry in entries {
            let identity = entry.device
            guard let backend = backends[identity.kind.platform],
                  let toolchain = checks[identity.kind.platform]?.toolchain,
                  let running = await backend.bootIdentity(of: identity, with: toolchain),
                  entry.boot.isSameBoot(as: running) else {
                forget(identity)
                continue
            }
            adoptSavedAttachments(of: identity)
            lastUse[identity] = clock.now
            if !attachments.values.contains(where: { $0.values.contains(identity) }) { await stop(identity) }
        }
        saveRecord()
        rescheduleIdleCheck()
    }

    private func forget(_ identity: SimulatorDeviceIdentity) {
        startedByYardlet[identity] = nil
        lastUse[identity] = nil
    }

    private func saveRecord() {
        record.save(startedByYardlet.values.sorted { $0.bootedAt < $1.bootedAt })
    }

    private func rescheduleIdleCheck() {
        idleCheck?.cancel()
        idleCheck = nil
        guard isEnabled, let next = startedByYardlet.keys.compactMap(stopDeadline(for:)).min() else { return }
        let clock = clock
        idleCheck = Task { @MainActor [weak self] in
            do { try await clock.sleep(until: next) } catch { return }
            await self?.stopIdleDevices()
        }
    }
}

extension SimulatorBootIdentity {
    func isSameBoot(as other: SimulatorBootIdentity) -> Bool {
        guard processID == other.processID, avdName == other.avdName else { return false }
        guard let start = processStartMicroseconds, let otherStart = other.processStartMicroseconds else { return true }
        return start == otherStart
    }
}

enum SimulatorDeviceOrder {
    static func sorted(_ devices: [SimulatorDevice]) -> [SimulatorDevice] {
        let indexed = Array(devices.enumerated())
        return indexed.sorted { left, right in
            let (a, b) = (left.element, right.element)
            let (aOn, bOn) = (a.state.isRunning, b.state.isRunning)
            if aOn != bOn { return aOn }
            if a.platform != b.platform { return a.platform == .iOS }
            if !aOn, a.platform == .iOS, a.osVersion != b.osVersion {
                return isNewer(a.osVersion, than: b.osVersion)
            }
            return left.offset < right.offset
        }.map(\.element)
    }

    static func isNewer(_ version: String, than other: String) -> Bool {
        let parts = version.split(separator: ".").map { Int($0) ?? 0 }
        let otherParts = other.split(separator: ".").map { Int($0) ?? 0 }
        for index in 0..<max(parts.count, otherParts.count) {
            let (a, b) = (index < parts.count ? parts[index] : 0, index < otherParts.count ? otherParts[index] : 0)
            if a != b { return a > b }
        }
        return false
    }
}
