import Foundation
import Observation

struct CLIUpdateRecord: Codable, Equatable, Sendable {
    var verifiedVersion: String?
    var verifiedExecutable: String?
    var failedVersion: String?
    var unreadVersion: String?
    var previous: CLIPreviousVersion?
    var lastCheck: Date?
    var running: CLIRunningUpdate?
}

struct CLIRunningUpdate: Codable, Equatable, Sendable {
    var launcher: String
    var from: String?
    var to: String?
    var previous: CLIPreviousVersion?
    var copies: [CLIKeptCopy]
}

struct CLIKeptCopy: Codable, Equatable, Sendable {
    var original: String
    var copy: String
}

struct CLIPreviousVersion: Codable, Equatable, Sendable {
    var version: String
    var executable: String
    var isCopy: Bool
}

struct CLIUpdateNotice: Equatable, Sendable {
    let harness: HarnessKind
    let failedVersion: String
    let restoredVersion: String?

    var message: String {
        if let restoredVersion {
            return L10n.format("%1$@ %2$@ did not pass Yardlet's check, so Yardlet went back to %3$@.",
                               harness.displayName, failedVersion, restoredVersion)
        }
        return L10n.format("%1$@ %2$@ did not pass Yardlet's check, and no earlier version is available to go back to.",
                           harness.displayName, failedVersion)
    }
}

@MainActor
@Observable
final class CLIUpdateCenter {
    enum Phase: Equatable, Sendable {
        case idle
        case checking
        case waitingForTasks
        case verifying
        case updating
    }

    enum Outcome: Equatable, Sendable {
        case updated(from: String, to: String)
        case failedWithoutPrevious(String)
        case couldNotVerifyCurrent(String)
        case updateFailed(String)
    }

    struct Row: Identifiable, Equatable {
        let harness: HarnessKind
        var method: CLIInstallMethod
        var plan: CLIUpdatePlan
        var installed: String?
        var latest: CLILatest?
        var phase: Phase = .idle
        var outcome: Outcome?
        var decision: CLIUpdateDecision?

        var id: HarnessKind { harness }
    }

    struct Dependencies {
        var runtimes: @MainActor () -> [HarnessKind: URL]
        var busyHarnesses: @MainActor () -> Set<HarnessKind>
        var runner: any CLICommandRunning
        var verifier: any CLIVerifying
        var overrides: CLIRuntimeOverrides
        var defaults: UserDefaults
        var previousVersionsDirectory: URL
        var environment: [String: String] = ProcessInfo.processInfo.environment
        var isInUse: @Sendable (CLIUpdatePlan) async -> Bool = { _ in false }
        var now: @MainActor () -> Date = { Date() }
        var sleep: @Sendable (TimeInterval) async throws -> Void = { seconds in
            try await Task.sleep(for: .seconds(seconds), clock: .continuous)
        }
        var runtimeChanged: @MainActor (HarnessKind, URL) async -> Void = { _, _ in }
    }

    static let enabledKey = "cliUpdate.autoUpdate"
    static let recordsKey = "cliUpdate.records"

    private(set) var rows: [Row] = []
    private(set) var notice: CLIUpdateNotice?
    private(set) var isAutoUpdateEnabled: Bool
    private(set) var lastCheckAll: Date?
    @ObservationIgnored private var records: [String: CLIUpdateRecord]
    @ObservationIgnored private let dependencies: Dependencies
    @ObservationIgnored private var waiting: Set<HarnessKind> = []
    @ObservationIgnored private var queue: Task<Void, Never>?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var sleeper: Task<Void, any Error>?
    @ObservationIgnored private var isWoken = false
    @ObservationIgnored private var startedAt: Date?

    init(dependencies: Dependencies) {
        self.dependencies = dependencies
        isAutoUpdateEnabled = dependencies.defaults.object(forKey: Self.enabledKey) as? Bool ?? true
        records = dependencies.defaults.data(forKey: Self.recordsKey)
            .flatMap { try? JSONDecoder().decode([String: CLIUpdateRecord].self, from: $0) } ?? [:]
        forgetRetiredHarnesses()
        refreshRows()
    }

    private func forgetRetiredHarnesses() {
        for harness in HarnessCatalog.retired {
            if dependencies.overrides.entry(for: harness) != nil { dependencies.overrides.set(nil, for: harness) }
            let copies = dependencies.previousVersionsDirectory.appending(path: harness.rawValue, directoryHint: .isDirectory)
            if FileManager.default.fileExists(atPath: copies.path(percentEncoded: false)) {
                Task.detached(priority: .utility) { try? Trash.move(copies) }
            }
        }
        let kept = records.filter { !HarnessCatalog.retired.contains(HarnessKind(rawValue: $0.key)) }
        if kept.count != records.count {
            records = kept
            saveRecords()
        }
    }

    func setAutoUpdate(_ enabled: Bool) {
        guard enabled != isAutoUpdateEnabled else { return }
        isAutoUpdateEnabled = enabled
        dependencies.defaults.set(enabled, forKey: Self.enabledKey)
        guard !enabled else { return }
        let held = HarnessCatalog.builtIns.map(\.id).filter { dependencies.overrides.entry(for: $0) != nil }
        dependencies.overrides.removeAll()
        try? FileManager.default.removeItem(at: dependencies.previousVersionsDirectory)
        records = [:]
        saveRecords()
        waiting = []
        notice = nil
        for index in rows.indices {
            rows[index].outcome = nil
            if rows[index].phase == .waitingForTasks { rows[index].phase = .idle }
            rows[index].decision = .skip(.autoUpdateOff)
        }
        let runtimes = dependencies.runtimes()
        Task { for harness in held { if let url = runtimes[harness] { await dependencies.runtimeChanged(harness, url) } } }
    }

    func start(delaysFirstCheck: Bool = true) {
        guard loop == nil else { return }
        startedAt = delaysFirstCheck ? dependencies.now() : nil
        loop = Task { [weak self] in
            await self?.checkCutOffUpdates()
            while !Task.isCancelled {
                guard let self else { return }
                let next = CLIUpdateSchedule.next(lastCheckAll: self.lastCheckAll, hasWaiting: !self.waiting.isEmpty,
                                                  now: self.dependencies.now(), launchedAt: self.startedAt)
                let delay = next.at.timeIntervalSince(self.dependencies.now())
                if delay > 0 {
                    do {
                        guard try await self.sleep(for: delay) else { continue }
                    } catch {
                        return
                    }
                }
                guard !Task.isCancelled else { return }
                await self.run(next.pass)
            }
        }
    }

    func stop() {
        loop?.cancel()
        loop = nil
    }

    private func sleep(for delay: TimeInterval) async throws -> Bool {
        let sleep = dependencies.sleep
        let sleeper = Task { try await sleep(delay) }
        self.sleeper = sleeper
        isWoken = false
        defer { self.sleeper = nil }
        do {
            try await withTaskCancellationHandler { try await sleeper.value } onCancel: { sleeper.cancel() }
            return true
        } catch where isWoken {
            return false
        }
    }

    func run(_ pass: CLIUpdateSchedule.Pass) async {
        switch pass {
        case .checkAll: await checkAll()
        case .retryWaiting: await retryWaiting()
        }
    }

    func checkAll() async {
        lastCheckAll = dependencies.now()
        refreshRows()
        for harness in rows.map(\.harness) {
            await enqueue { await self.evaluate(harness, refreshesLatest: true) }
        }
    }

    func check(_ harness: HarnessKind) async {
        refreshRows()
        await enqueue { await self.evaluate(harness, refreshesLatest: true) }
    }

    func retryWaiting() async {
        for harness in waiting.sorted(by: { $0.rawValue < $1.rawValue }) {
            await enqueue { await self.evaluate(harness, refreshesLatest: false) }
        }
    }

    func checkCutOffUpdates() async {
        for harness in records.filter({ $0.value.running != nil }).keys.sorted().map({ HarnessKind(rawValue: $0) }) {
            await enqueue { await self.checkCutOffUpdate(of: harness) }
        }
    }

    func dismissNotice() { notice = nil }

    func row(for harness: HarnessKind) -> Row? { rows.first { $0.harness == harness } }

    func record(for harness: HarnessKind) -> CLIUpdateRecord? { records[harness.rawValue] }

    func heldVersion(for harness: HarnessKind) -> CLIRuntimeOverrides.Entry? {
        dependencies.overrides.entry(for: harness)
    }

    var isBusy: Bool { rows.contains { $0.phase != .idle && $0.phase != .waitingForTasks } }

    private func evaluate(_ harness: HarnessKind, refreshesLatest: Bool) async {
        guard let launcher = dependencies.runtimes()[harness] else {
            rows.removeAll { $0.harness == harness }
            waiting.remove(harness)
            return
        }
        let method = CLIInstallDetector.detect(harness: harness, executable: launcher)
        let plan = CLIUpdatePlan(harness: harness, launcher: launcher, method: method)
        update(harness) {
            $0.method = method
            $0.plan = plan
            $0.phase = .checking
        }
        defer { update(harness) { if $0.phase != .waitingForTasks { $0.phase = .idle } } }
        waiting.remove(harness)

        let installed = await version(of: plan)
        var latest = row(for: harness)?.latest
        if refreshesLatest || latest == nil {
            latest = await self.latest(plan, installed: installed)
            modifyRecord(harness) { $0.lastCheck = dependencies.now() }
        }
        update(harness) {
            $0.installed = installed
            $0.latest = latest
        }

        let isBusy = dependencies.busyHarnesses().contains(harness)
        if isAutoUpdateEnabled, let installed, dependencies.verifier.canVerify(harness) {
            let record = records[harness.rawValue] ?? CLIUpdateRecord()
            if record.verifiedVersion == nil {
                modifyRecord(harness) {
                    $0.verifiedVersion = installed
                    $0.verifiedExecutable = Self.resolvedPath(launcher)
                }
            } else if installed != record.verifiedVersion, installed != record.failedVersion {
                guard !isBusy else { return wait(harness) }
                await verifyOutsideUpdate(plan, installed: installed, record: record)
            }
        }

        let decision = CLIUpdateDecision.decide(
            autoUpdate: isAutoUpdateEnabled, plan: plan, canVerify: dependencies.verifier.canVerify(harness),
            latest: latest, failedVersion: records[harness.rawValue]?.failedVersion, isBusy: isBusy)
        update(harness) { $0.decision = decision }
        let isInUse = decision == .update ? await dependencies.isInUse(plan) : false
        switch decision {
        case .update where isInUse:
            update(harness) { $0.decision = .waitForIdle }
            wait(harness)
        case .update: await runUpdate(plan, installed: installed)
        case .waitForIdle: wait(harness)
        case .skip: break
        }
    }

    private func checkCutOffUpdate(of harness: HarnessKind) async {
        guard let cutOff = records[harness.rawValue]?.running else { return }
        defer { noteUpdateEnded(harness) }
        guard dependencies.verifier.canVerify(harness) else { return }
        let launcher = URL(filePath: cutOff.launcher)
        let plan = CLIUpdatePlan(harness: harness, launcher: launcher,
                                 method: CLIInstallDetector.detect(harness: harness, executable: launcher))
        update(harness) { $0.phase = .verifying }
        defer { update(harness) { $0.phase = .idle } }
        let installed = await version(of: plan)
        if await dependencies.verifier.verify(harness, executable: launcher) == .passed {
            guard let installed, installed != cutOff.from else { return }
            accept(plan, version: installed, previous: cutOff.previous)
            await dependencies.runtimeChanged(harness, launcher)
            return
        }
        let failed = installed ?? cutOff.to ?? L10n.string("unknown")
        let found = dependencies.runtimes()[harness]?.standardizedFileURL.path(percentEncoded: false)
        if found != launcher.standardizedFileURL.path(percentEncoded: false), await Self.putBack(cutOff.copies),
           await dependencies.verifier.verify(harness, executable: launcher) == .passed {
            notice = CLIUpdateNotice(harness: harness, failedVersion: failed, restoredVersion: cutOff.previous?.version)
            await dependencies.runtimeChanged(harness, launcher)
            refreshRows()
            return
        }
        await goBack(plan, failed: failed, isRead: installed != nil,
                     to: cutOff.previous.flatMap { Self.isProgram($0.executable) ? $0 : nil })
    }

    private func noteUpdateRuns(_ plan: CLIUpdatePlan, installed: String?, previous: CLIPreviousVersion?,
                                copies: [CLIKeptCopy]) async {
        var target: String?
        if case let .available(version)? = row(for: plan.harness)?.latest { target = version }
        modifyRecord(plan.harness) {
            $0.running = CLIRunningUpdate(launcher: plan.launcher.path(percentEncoded: false), from: installed, to: target,
                                          previous: previous, copies: copies)
        }
        nonisolated(unsafe) let defaults = dependencies.defaults
        await Task.detached(priority: .userInitiated) { _ = defaults.synchronize() }.value
    }

    private func noteUpdateEnded(_ harness: HarnessKind) {
        guard records[harness.rawValue]?.running != nil else { return }
        modifyRecord(harness) { $0.running = nil }
    }

    private static func putBack(_ copies: [CLIKeptCopy]) async -> Bool {
        guard !copies.isEmpty else { return false }
        return await Task.detached(priority: .userInitiated) { () -> Bool in
            let manager = FileManager.default
            let places = copies.map { copy in
                let original = URL(filePath: copy.original)
                return (kept: URL(filePath: copy.copy), original: original, new: original.deletingLastPathComponent()
                    .appending(path: ".yardlet-\(UUID().uuidString)"))
            }
            defer { for place in places { try? manager.removeItem(at: place.new) } }
            do {
                for place in places {
                    try manager.createDirectory(at: place.original.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try manager.copyItem(at: place.kept, to: place.new)
                }
                for place in places {
                    if manager.fileExists(atPath: place.original.path(percentEncoded: false)) {
                        try manager.removeItem(at: place.original)
                    }
                    try manager.moveItem(at: place.new, to: place.original)
                }
                return true
            } catch {
                return false
            }
        }.value
    }

    private func wait(_ harness: HarnessKind) {
        guard isAutoUpdateEnabled else { return }
        waiting.insert(harness)
        update(harness) { $0.phase = .waitingForTasks }
        isWoken = true
        sleeper?.cancel()
    }

    private func verifyOutsideUpdate(_ plan: CLIUpdatePlan, installed: String, record: CLIUpdateRecord) async {
        let harness = plan.harness
        update(harness) { $0.phase = .verifying }
        guard case let .failed(reason) = await dependencies.verifier.verify(harness, executable: plan.launcher) else {
            accept(plan, version: installed, previous: record.previous)
            await dependencies.runtimeChanged(harness, plan.launcher)
            return
        }
        var candidates: [CLIPreviousVersion] = []
        if let verifiedVersion = record.verifiedVersion, let earlier = record.verifiedExecutable {
            candidates.append(CLIPreviousVersion(version: verifiedVersion, executable: earlier, isCopy: false))
        }
        if let previous = record.previous { candidates.append(previous) }
        let current = Self.resolvedPath(plan.launcher)
        for candidate in candidates
        where candidate.executable != current && Self.isProgram(candidate.executable) {
            if await dependencies.verifier.verify(harness, executable: URL(filePath: candidate.executable)) == .passed {
                await goBack(plan, failed: installed, to: candidate)
                return
            }
        }
        update(harness) { $0.outcome = .couldNotVerifyCurrent(reason) }
    }

    private func runUpdate(_ plan: CLIUpdatePlan, installed: String?) async {
        let harness = plan.harness
        guard let updateCommand = plan.updateCommand else { return }
        let held = dependencies.overrides.entry(for: harness)
        let running = held.map { URL(filePath: $0.target) } ?? plan.launcher

        update(harness) { $0.phase = .verifying }
        if case let .failed(reason) = await dependencies.verifier.verify(harness, executable: running) {
            update(harness) { $0.outcome = .couldNotVerifyCurrent(reason) }
            return
        }
        if held == nil, let installed, installed != records[harness.rawValue]?.verifiedVersion {
            accept(plan, version: installed, previous: records[harness.rawValue]?.previous)
        }

        update(harness) { $0.phase = .updating }
        let previous: CLIPreviousVersion?
        var copies: [CLIKeptCopy] = []
        if let held {
            previous = records[harness.rawValue]?.previous
                ?? CLIPreviousVersion(version: held.version, executable: held.target, isCopy: false)
        } else if let installed {
            switch plan.retention {
            case .installerKeepsEarlierVersions:
                previous = CLIPreviousVersion(version: installed, executable: Self.resolvedPath(plan.launcher), isCopy: false)
            case .yardletCopy, .yardletCopyOfShim:
                let kept = await keepCopy(plan.retention, version: installed, harness: harness)
                previous = kept?.version
                copies = kept?.copies ?? []
                guard let previous else {
                    update(harness) { $0.outcome = .updateFailed(L10n.string("Yardlet could not keep the current version")) }
                    return
                }
                modifyRecord(harness) { $0.previous = previous }
            case .none:
                return
            }
        } else {
            previous = nil
        }

        guard isAutoUpdateEnabled else { return forgetWhatWasKept() }
        if let previous, !Self.isProgram(previous.executable) {
            update(harness) { $0.outcome = .updateFailed(L10n.string("Yardlet could not keep the current version")) }
            return
        }
        guard !dependencies.busyHarnesses().contains(harness) else {
            update(harness) { $0.decision = .waitForIdle }
            return wait(harness)
        }
        await noteUpdateRuns(plan, installed: installed, previous: previous, copies: copies)
        defer { noteUpdateEnded(harness) }
        let result = await dependencies.runner.run(updateCommand)
        guard result.succeeded else {
            update(harness) { $0.outcome = .updateFailed(result.failureSummary) }
            return
        }
        let after = await version(of: plan)
        update(harness) { $0.installed = after }
        let newest: String? = if case let .available(version)? = row(for: harness)?.latest { version } else { nil }
        if let after, after == installed {
            update(harness) {
                if newest != nil {
                    $0.outcome = .updateFailed(L10n.format("The update ended, but version %@ is still installed", after))
                } else {
                    $0.outcome = nil
                    $0.latest = .upToDate
                }
            }
            return
        }

        update(harness) { $0.phase = .verifying }
        if await dependencies.verifier.verify(harness, executable: plan.launcher) == .passed {
            if let after { accept(plan, version: after, previous: previous) }
            update(harness) {
                $0.outcome = if let installed, let after { .updated(from: installed, to: after) } else { nil }
                if after != nil { $0.latest = .upToDate }
            }
            await dependencies.runtimeChanged(harness, plan.launcher)
        } else {
            await goBack(plan, failed: after ?? newest ?? L10n.string("unknown"), isRead: after != nil,
                         to: previous.flatMap { Self.isProgram($0.executable) ? $0 : nil })
        }
    }

    private func accept(_ plan: CLIUpdatePlan, version: String, previous: CLIPreviousVersion?) {
        let harness = plan.harness
        dependencies.overrides.set(nil, for: harness)
        modifyRecord(harness) {
            $0.verifiedVersion = version
            $0.verifiedExecutable = Self.resolvedPath(plan.launcher)
            $0.failedVersion = nil
            $0.unreadVersion = nil
            $0.previous = previous
        }
        if isAutoUpdateEnabled { pruneCopies(of: harness, keeping: previous) } else { forgetWhatWasKept() }
        update(harness) { $0.outcome = nil }
    }

    private func forgetWhatWasKept() {
        try? FileManager.default.removeItem(at: dependencies.previousVersionsDirectory)
        records = [:]
        saveRecords()
    }

    private func goBack(_ plan: CLIUpdatePlan, failed: String, isRead: Bool = true, to previous: CLIPreviousVersion?) async {
        let harness = plan.harness
        guard isAutoUpdateEnabled else {
            dependencies.overrides.set(nil, for: harness)
            try? FileManager.default.removeItem(at: dependencies.previousVersionsDirectory)
            return
        }
        modifyRecord(harness) {
            $0.failedVersion = isRead || $0.unreadVersion == failed ? failed : nil
            $0.unreadVersion = isRead ? nil : failed
            if let previous { $0.previous = previous }
        }
        if let previous {
            dependencies.overrides.set(CLIRuntimeOverrides.Entry(
                launcher: plan.launcher.standardizedFileURL.path(percentEncoded: false),
                installed: Self.resolvedPath(plan.launcher), target: previous.executable,
                failedVersion: failed, version: previous.version), for: harness)
            update(harness) { $0.outcome = nil }
        } else {
            dependencies.overrides.set(nil, for: harness)
            update(harness) { $0.outcome = .failedWithoutPrevious(failed) }
        }
        notice = CLIUpdateNotice(harness: harness, failedVersion: failed, restoredVersion: previous?.version)
        await dependencies.runtimeChanged(harness, plan.launcher)
    }

    private func version(of plan: CLIUpdatePlan) async -> String? {
        let result = await dependencies.runner.run(plan.versionCommand)
        return result.succeeded ? CLIVersion.parse(result.stdout + "\n" + result.stderr) : nil
    }

    private func latest(_ plan: CLIUpdatePlan, installed: String?) async -> CLILatest {
        let commands = plan.checkCommands(environment: dependencies.environment)
        guard let last = commands.last else { return .unknown }
        for command in commands.dropLast() { _ = await dependencies.runner.run(command) }
        return plan.latest(from: await dependencies.runner.run(last), installed: installed)
    }

    private func keepCopy(_ retention: CLIPreviousVersionRetention, version: String,
                          harness: HarnessKind) async -> (version: CLIPreviousVersion, copies: [CLIKeptCopy])? {
        let folder = dependencies.previousVersionsDirectory
            .appending(path: harness.rawValue, directoryHint: .isDirectory)
            .appending(path: version, directoryHint: .isDirectory)
        let copies: [(from: URL, to: URL)]
        let target: URL
        switch retention {
        case let .yardletCopy(root, executable):
            let copy = folder.appending(path: root.lastPathComponent)
            copies = [(root, copy)]
            target = PathRules.current.relativePath(of: CLIInstallDetector.executable(executable, inside: root), in: root)
                .map { $0.isEmpty ? copy : copy.appending(path: $0) } ?? copy
        case let .yardletCopyOfShim(shim, package):
            guard let place = PathRules.current.relativePath(of: package, in: shim.deletingLastPathComponent()) else { return nil }
            target = folder.appending(path: shim.lastPathComponent)
            copies = [(package, folder.appending(path: place)), (shim, target)]
        case .installerKeepsEarlierVersions, .none:
            return nil
        }
        let copied = await Task.detached(priority: .utility) { () -> Bool in
            let manager = FileManager.default
            if ExecutableLookup.current.isProgram(target) { return true }
            try? manager.removeItem(at: folder)
            do {
                try manager.createDirectory(at: folder, withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700])
                for (source, copy) in copies {
                    try manager.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try manager.copyItem(at: source, to: copy)
                }
            } catch {
                try? manager.removeItem(at: folder)
                return false
            }
            return ExecutableLookup.current.isProgram(target)
        }.value
        guard copied else { return nil }
        return (CLIPreviousVersion(version: version, executable: target.path(percentEncoded: false), isCopy: true),
                copies.map { CLIKeptCopy(original: $0.from.path(percentEncoded: false), copy: $0.to.path(percentEncoded: false)) })
    }

    private func pruneCopies(of harness: HarnessKind, keeping previous: CLIPreviousVersion?) {
        let folder = dependencies.previousVersionsDirectory.appending(path: harness.rawValue, directoryHint: .isDirectory)
        let kept = previous.flatMap { $0.isCopy ? $0.version : nil }
        for entry in (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        where entry != kept {
            try? FileManager.default.removeItem(at: folder.appending(path: entry))
        }
    }

    private func refreshRows() {
        let runtimes = dependencies.runtimes()
        rows = HarnessCatalog.builtIns.compactMap { descriptor -> Row? in
            guard let launcher = runtimes[descriptor.id] else { return nil }
            if var existing = row(for: descriptor.id) {
                if existing.plan.launcher != launcher {
                    let method = CLIInstallDetector.detect(harness: descriptor.id, executable: launcher)
                    existing.method = method
                    existing.plan = CLIUpdatePlan(harness: descriptor.id, launcher: launcher, method: method)
                    existing.installed = nil
                    existing.latest = nil
                }
                return existing
            }
            let method = CLIInstallDetector.detect(harness: descriptor.id, executable: launcher)
            return Row(harness: descriptor.id, method: method,
                       plan: CLIUpdatePlan(harness: descriptor.id, launcher: launcher, method: method))
        }
    }

    private func update(_ harness: HarnessKind, _ change: (inout Row) -> Void) {
        guard let index = rows.firstIndex(where: { $0.harness == harness }) else { return }
        change(&rows[index])
    }

    private func modifyRecord(_ harness: HarnessKind, _ change: (inout CLIUpdateRecord) -> Void) {
        var record = records[harness.rawValue] ?? CLIUpdateRecord()
        change(&record)
        records[harness.rawValue] = record
        saveRecords()
    }

    private func saveRecords() {
        if records.isEmpty {
            dependencies.defaults.removeObject(forKey: Self.recordsKey)
        } else if let data = try? JSONEncoder().encode(records) {
            dependencies.defaults.set(data, forKey: Self.recordsKey)
        }
    }

    private func enqueue(_ work: @escaping @MainActor () async -> Void) async {
        let previous = queue
        let task = Task { @MainActor in
            await previous?.value
            await work()
        }
        queue = task
        await task.value
    }

    private static func isProgram(_ path: String) -> Bool {
        ExecutableLookup.current.isProgram(URL(filePath: path))
    }

    private static func resolvedPath(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path(percentEncoded: false)
    }
}

struct CLIUpdateRowPresentation: Equatable {
    var method: String
    var versions: String
    var status: String?
    var isWarning: Bool

    init(row: CLIUpdateCenter.Row, held: CLIRuntimeOverrides.Entry?) {
        method = Self.methodText(row.method)
        let installed = row.installed ?? L10n.string("unknown")
        switch (row.method, row.latest) {
        case (.appBundled, _), (.manual, _), (_, nil), (_, .unknown?):
            versions = L10n.format("Installed %@", installed)
        case let (_, .available(latest)?):
            versions = L10n.format("Installed %1$@ · Latest %2$@", installed, latest)
        case (_, .upToDate?):
            versions = L10n.format("Installed %1$@ · Latest %2$@", installed, installed)
        case (_, .failed?):
            versions = L10n.format("Installed %@ · Could not check for a newer version", installed)
        }

        isWarning = false
        switch row.phase {
        case .checking: status = L10n.string("Checking…"); return
        case .verifying: status = L10n.string("Checking that Yardlet can use it…"); return
        case .updating: status = L10n.string("Updating…"); return
        case .waitingForTasks: status = L10n.string("Updates when its tasks finish"); return
        case .idle: break
        }
        if let held {
            isWarning = true
            status = L10n.format("%1$@ did not pass Yardlet's check, so Yardlet runs %2$@", held.failedVersion, held.version)
            return
        }
        switch row.outcome {
        case let .updated(from, to)?:
            status = L10n.format("Updated from %1$@ to %2$@", from, to)
            return
        case let .failedWithoutPrevious(version)?:
            isWarning = true
            status = L10n.format("%@ did not pass Yardlet's check", version)
            return
        case let .couldNotVerifyCurrent(reason)?:
            isWarning = true
            status = L10n.format("Yardlet could not check the current version, so it did not update it: %@", reason)
            return
        case let .updateFailed(reason)?:
            isWarning = true
            status = L10n.format("Update failed: %@", reason)
            return
        case nil:
            break
        }
        switch row.method {
        case let .appBundled(app):
            status = L10n.format("Updated with the %@ app", app)
            return
        case .manual:
            status = L10n.string("Update it yourself")
            return
        default:
            break
        }
        switch row.decision {
        case .skip(.cannotVerify)?, .skip(.cannotKeepPrevious)?:
            status = L10n.string("Yardlet cannot check or undo an update of this CLI, so it does not update it")
        case .skip(.failedBefore)?:
            if case let .available(version)? = row.latest {
                isWarning = true
                status = L10n.format("%@ did not pass Yardlet's check", version)
            } else { status = nil }
        case .skip(.upToDate)?:
            status = L10n.string("Up to date")
        default:
            if case .available? = row.latest { status = L10n.string("Update available") }
            else if case .upToDate? = row.latest { status = L10n.string("Up to date") }
            else { status = nil }
        }
    }

    static func checkedText(_ last: Date) -> String {
        L10n.format("Checked %@ · checks every 6 hours", Calendar.current.isDateInToday(last)
            ? last.formatted(date: .omitted, time: .shortened)
            : last.formatted(date: .abbreviated, time: .shortened))
    }

    static func newerInstallText(_ install: RuntimeSelectionStore.Install, harness: HarnessKind) -> String {
        L10n.format("Newer version installed: %1$@ · %2$@", install.version,
                    methodText(CLIInstallDetector.detect(harness: harness, executable: install.url)))
    }

    static func methodText(_ method: CLIInstallMethod) -> String {
        switch method {
        case let .homebrewFormula(name, _): L10n.format("Homebrew formula %@", name)
        case let .homebrewCask(token, _, _): L10n.format("Homebrew cask %@", token)
        case let .npmGlobal(package, _, _): L10n.format("npm global package %@", package)
        case let .selfUpdater(updater): L10n.format("Updates itself (%@)", updater.commandText)
        case let .appBundled(app): L10n.format("Comes with the %@ app", app)
        case .manual: L10n.string("Installed by hand")
        }
    }
}
