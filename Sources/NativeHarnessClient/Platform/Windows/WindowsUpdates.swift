import Foundation
import Observation
import WinSDK
import YardletRemote

enum UpdateCheckPreference {
    static let key = "YardletChecksForUpdates"

    static func isOn(in defaults: UserDefaults = .yardlet) -> Bool {
        defaults.object(forKey: key) as? Bool ?? true
    }

    static func setOn(_ isOn: Bool, in defaults: UserDefaults = .yardlet) {
        defaults.set(isOn, forKey: key)
    }
}

struct UpdateCheckAnswer {
    static let stay: Duration = .seconds(60)

    private(set) var isChecking = false
    private var words: String?
    private var seen: ContinuousClock.Instant?

    mutating func begin() {
        isChecking = true
        forget()
    }

    mutating func end(_ outcome: AppUpdateOutcome) {
        isChecking = false
        seen = nil
        words = switch outcome {
        case .none: L10n.string("Up to date")
        case .downloaded: nil
        case let .failed(reason): L10n.format("Couldn't check for updates: %@", AppUpdateOutcome.words(for: reason))
        }
    }

    mutating func forget() {
        words = nil
        seen = nil
    }

    mutating func shown(isSeen: Bool, at time: ContinuousClock.Instant = .now) -> String? {
        if let seen, time - seen >= Self.stay {
            forget()
        } else if isSeen, words != nil, seen == nil {
            seen = time
        }
        return words
    }
}

@MainActor
@Observable
final class WindowsUpdater {
    static let installerLog = #"%LOCALAPPDATA%\velopack\velopack_YardletApp.log"#
    nonisolated static let feedFileName = "YardletUpdateFeed"

    @ObservationIgnored private let manager: any AppUpdateSource
    @ObservationIgnored private let log: @MainActor (String) -> Void
    @ObservationIgnored private let patience: AppUpdatePatience
    @ObservationIgnored private let record: UpdateRecord
    @ObservationIgnored private var checks: Task<Void, Never>?
    @ObservationIgnored private var activeCheck: Task<AppUpdateOutcome, Never>?
    @ObservationIgnored private var checkNumber = 0
    @ObservationIgnored private var lastGivenUp = 0
    @ObservationIgnored private var lastWord = SuspendingClock.now
    @ObservationIgnored private var waiting: Task<Void, Never>?
    @ObservationIgnored private var isApplied = false
    @ObservationIgnored private var restart = AppUpdateRestart.none
    @ObservationIgnored private var confirmedVersion: String?
    private(set) var downloaded: String? {
        didSet { if downloaded != nil, downloaded != notInstalled { notInstalled = nil } }
    }
    private(set) var download: AppUpdateDownload?
    private(set) var isWaiting = false
    private(set) var leavesRestart = false
    private(set) var automaticChecks = 0
    private(set) var notInstalled: String?
    private(set) var silence: String?

    var line: MenuBarMenu.UpdateLine? {
        isWaiting ? .waiting : downloaded.map { .ready(build: $0, requiresConfirmation: requiresConfirmation) }
    }

    var offer: AppUpdateOffer? { downloaded.map { AppUpdateOffer(version: $0, over: manager.currentVersion) } }

    var requiresConfirmation: Bool { offer?.requiresConfirmation ?? false }

    var willApplyOnExit: Bool {
        manager.pendingVersion.map {
            AppUpdateVersion.mayInstall($0, over: manager.currentVersion, confirmed: confirmedVersion)
        } ?? false
    }

    static func installed(log: @escaping @MainActor (String) -> Void) -> WindowsUpdater? {
#if DEBUG
        if let standIn = StandInUpdates() { return WindowsUpdater(manager: standIn, log: log) }
#endif
        guard let library = VelopackLibrary.shared,
              let feed = feed(besides: Bundle.main.executableURL),
              let manager = VelopackManager(library: library, feed: feed) else { return nil }
        return WindowsUpdater(manager: manager, log: log)
    }

    init(manager: any AppUpdateSource, patience: AppUpdatePatience = AppUpdatePatience(), record: UpdateRecord = UpdateRecord(),
         log: @escaping @MainActor (String) -> Void) {
        self.manager = manager
        self.patience = patience
        self.record = record
        self.log = log
    }

    var checksAutomatically: Bool {
        get { UpdateCheckPreference.isOn() }
        set {
            guard newValue != UpdateCheckPreference.isOn() else { return }
            UpdateCheckPreference.setOn(newValue)
            log("update: automatic checks \(newValue ? "on" : "off")")
            checks?.cancel()
            checks = nil
            silence = nil
            record.answer()
            checkFromTimeToTime()
        }
    }

    func start() {
        log("update: current \(manager.currentVersion)")
        notInstalled = record.takeNotInstalled(by: manager.currentVersion)
        if let notInstalled { log("update: \(notInstalled) was not put in place") }
        let manager = manager
        Task { [weak self] in
            let pending = await Task.detached(priority: .utility) { manager.pendingVersion }.value
            self?.takeUp(pending)
        }
    }

    private func takeUp(_ pending: String?) {
        if let pending, pending != notInstalled, downloaded == nil, !isApplied {
            log("update: \(pending) was downloaded earlier")
            downloaded = pending
            checks?.cancel()
        }
        checkFromTimeToTime()
    }

    private func checkFromTimeToTime() {
        guard checks == nil, downloaded == nil, !isApplied, checksAutomatically else { return }
        checks = Task { [weak self] in
            var failures = 0
            while !Task.isCancelled {
                guard let outcome = await self?.checkOnce() else { return }
                guard let self else { return }
                self.log("update: \(outcome.note)")
                if case .failed = outcome { failures += 1 } else { failures = 0 }
                self.automaticChecks += 1
                if case let .downloaded(version) = outcome {
                    self.downloaded = version
                    return
                }
                try? await Task.sleep(for: self.patience.pause(afterFailures: failures))
            }
        }
    }

    var currentVersion: String { manager.currentVersion }

    func check() async -> AppUpdateOutcome {
        if let downloaded { return .downloaded(downloaded) }
        let outcome = await checkOnce()
        log("update: checked, \(outcome.note)")
        if case let .downloaded(version) = outcome {
            downloaded = version
            checks?.cancel()
        }
        return outcome
    }

    private func checkOnce() async -> AppUpdateOutcome {
        if let activeCheck { return await activeCheck.value }
        checkNumber += 1
        lastWord = .now
        let manager = manager, number = checkNumber
        let (answers, answer) = AsyncStream.makeStream(of: AppUpdateOutcome.self)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let outcome = manager.checkAndDownload { download in
                Task { @MainActor in self?.heard(download, in: number) }
            }
            answer.yield(outcome)
            Task { @MainActor in self?.ended(outcome, in: number) }
        }
        let check = Task { [weak self] in
            let silence = Task {
                await self?.waitForSilence()
                if !Task.isCancelled { answer.yield(.failed(AppUpdateOutcome.noAnswer)) }
            }
            defer { silence.cancel() }
            for await outcome in answers { return outcome }
            return .failed(AppUpdateOutcome.noAnswer)
        }
        activeCheck = check
        let outcome = await check.value
        if outcome == .failed(AppUpdateOutcome.noAnswer) { lastGivenUp = number }
        if activeCheck == check {
            activeCheck = nil
            download = nil
        }
        note(outcome)
        return outcome
    }

    private func note(_ outcome: AppUpdateOutcome) {
        guard case let .failed(reason) = outcome else {
            silence = nil
            return record.answer()
        }
        silence = record.fail().map {
            L10n.format("Yardlet hasn't been able to check for updates since %@: %@", $0.formatted(date: .abbreviated, time: .omitted),
                        AppUpdateOutcome.words(for: reason))
        }
    }

    private func heard(_ next: AppUpdateDownload, in number: Int) {
        guard activeCheck != nil, number == checkNumber, next != download else { return }
        lastWord = .now
        if download == nil { log("update: downloading \(next.version)") }
        download = next
    }

    private func ended(_ outcome: AppUpdateOutcome, in number: Int) {
        guard number <= lastGivenUp, downloaded == nil, !isApplied, case let .downloaded(version) = outcome else { return }
        log("update: downloaded \(version) after all")
        note(outcome)
        downloaded = version
        checks?.cancel()
    }

    private func waitForSilence() async {
        while !Task.isCancelled {
            let left = (download == nil ? patience.forAnswer : patience.forProgress) - (SuspendingClock.now - lastWord)
            guard left > .zero else { return }
            try? await Task.sleep(for: left)
        }
    }

    func prepareToLeave(_ plan: AppQuitPlan) {
        restart = plan.restart
        confirmedVersion = plan.confirmedVersion
    }

    func applyOnExit() {
        guard !isApplied else { return }
        isApplied = true
        checks?.cancel()
        waiting?.cancel()
        let handOver = manager.applyPendingAfterExit(restart, confirmedVersion: confirmedVersion)
        if case let .handedOver(version) = handOver {
            record.handOver(version, from: manager.currentVersion)
            return log("update: applying \(version) once Yardlet quits")
        }
        if case let .left(version) = handOver { log("update: \(version) is left until the person chooses it") }
        leavesRestart = restart != .none
        if leavesRestart { log("update: not handed over, so Yardlet opens again as it is") }
    }

    func waitForTasks(activeTasks: @escaping @MainActor () -> Int, now: @escaping @MainActor () -> Date = { SteadyTime.now },
                      interval: Duration = YardletUpdateWaitPolicy.checkInterval,
                      restart: @escaping @MainActor () -> Void) {
        waiting?.cancel()
        isWaiting = true
        log("update: waiting for tasks")
        waiting = Task { [weak self] in
            var quietSince: Date?
            while !Task.isCancelled {
                switch YardletUpdateWaitPolicy.step(activeTasks: activeTasks(), quietSince: quietSince, now: now()) {
                case let .wait(since):
                    quietSince = since
                case .install:
                    guard let self, self.isWaiting else { return }
                    self.log("update: no task has run for a while")
                    return restart()
                }
                try? await Task.sleep(for: interval)
            }
        }
    }

    func stopWaiting() {
        guard isWaiting else { return }
        waiting?.cancel()
        waiting = nil
        isWaiting = false
        log("update: stopped waiting")
    }

    nonisolated static func feed(besides executable: URL?) -> String? {
        guard let folder = executable?.deletingLastPathComponent(),
              let text = try? String(contentsOf: folder.appending(path: feedFileName), encoding: .utf8),
              let line = text.split(whereSeparator: \.isNewline).first?.trimmingCharacters(in: .whitespaces),
              !line.isEmpty else { return nil }
        return line
    }
}

enum VelopackStart {
    static let appUserModelID = "velopack.YardletApp"
    static let restartVariable = "VELOPACK_RESTART"

    static func isHook(_ arguments: [String]) -> Bool {
        arguments.dropFirst().first?.lowercased().hasPrefix("--veloapp-") == true
    }

    @discardableResult
    static func run(appliesWaitingUpdate: Bool) -> String? {
        guard let library = VelopackLibrary.shared else { return nil }
        library.setHookAfterInstall { _, _ in VelopackStart.deployRuntime(within: 25) }
        library.setHookAfterUpdate { _, _ in VelopackStart.deployRuntime(within: 12) }
        library.setHookBeforeUninstall { _, _ in
            QAEventLog.append(WindowsNotificationRegistration.remove(appUserModelID: VelopackStart.appUserModelID,
                                                                     within: 45))
            let executable = Bundle.main.executableURL, folder = executable?.deletingLastPathComponent()
            QAEventLog.append(WindowsLinkProtocol.remove(executableFolder: folder))
            QAEventLog.append(WindowsBrowserRegistration.remove(executableFolder: folder))
            QAEventLog.append(WindowsStartupEntry(command: "").uninstall(executable))
        }
        let mayApply = appliesWaitingUpdate && !openedByUpdater()
        library.setAutoApplyOnStartup(false)
        library.appRun(nil)
        guard mayApply, let feed = WindowsUpdater.feed(besides: Bundle.main.executableURL),
              let manager = VelopackManager(library: library, feed: feed) else { return nil }
        switch manager.applyPendingAtStart(arguments: Array(CommandLine.arguments.dropFirst())) {
        case .nothing: return nil
        case let .left(version): return "start: \(version) is left until the person chooses it"
        case let .failed(version): return "start: \(version) could not be handed over"
        case .handedOver: ExitProcess(0)
        }
    }

    static func openedByUpdater(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        environment[restartVariable] != nil
    }

    private static func deployRuntime(within seconds: Int) {
        QAEventLog.append(WindowsAppRuntimeDeployment.ensure(within: seconds))
    }
}

final class VelopackManager: AppUpdateSource, @unchecked Sendable {
    private final class Listener: Sendable {
        let tell: @Sendable (Int) -> Void
        init(_ tell: @escaping @Sendable (Int) -> Void) { self.tell = tell }
    }

    private let library: VelopackLibrary
    private let pointer: UnsafeMutableRawPointer

    init?(library: VelopackLibrary, feed: String) {
        var manager: UnsafeMutableRawPointer?
        let made: Bool
        if Self.isGitHubRepository(feed) {
            guard let source = feed.withCString({ library.newSourceGitHub($0, nil, false) }) else { return nil }
            made = library.newUpdateManagerWithSource(source, nil, nil, &manager)
            library.freeSource(source)
        } else {
            made = feed.withCString { library.newUpdateManager($0, nil, nil, &manager) }
        }
        guard made, let manager else { return nil }
        self.library = library
        pointer = manager
    }

    deinit {
        library.freeUpdateManager(pointer)
    }

    var currentVersion: String {
        library.string { library.getCurrentVersion(pointer, $0, $1) }
    }

    var pendingVersion: String? {
        var asset: UnsafeMutableRawPointer?
        guard library.updatePendingRestart(pointer, &asset), let asset else { return nil }
        defer { library.freeAsset(asset) }
        return Self.version(of: asset)
    }

    func checkAndDownload(telling: @escaping @Sendable (AppUpdateDownload) -> Void) -> AppUpdateOutcome {
        var info: UnsafeMutableRawPointer?
        if let ended = Self.outcome(ofCheck: library.checkForUpdates(pointer, &info), error: library.lastError) { return ended }
        guard let info else { return .failed(AppUpdateOutcome.missingInformation) }
        defer { library.freeUpdateInfo(info) }
        let version = Self.version(of: info.load(as: UnsafeMutableRawPointer?.self))
        let listener = Listener { telling(AppUpdateDownload(version: version, percent: $0)) }
        let isDownloaded = withExtendedLifetime(listener) {
            library.downloadUpdates(pointer, info, { listener, percent in
                listener.map { Unmanaged<Listener>.fromOpaque($0).takeUnretainedValue().tell(percent) }
            }, Unmanaged.passUnretained(listener).toOpaque())
        }
        return isDownloaded ? .downloaded(version) : .failed(library.lastError)
    }

    static func outcome(ofCheck code: Int8, error: @autoclosure () -> String) -> AppUpdateOutcome? {
        switch code {
        case VelopackLibrary.updateAvailable: nil
        case VelopackLibrary.updateError: .failed(error())
        case VelopackLibrary.noUpdate: AppUpdateOutcome.none
        default: .failed(AppUpdateOutcome.nothingPublished)
        }
    }

    func applyPendingAfterExit(_ restart: AppUpdateRestart, confirmedVersion: String?) -> AppUpdateHandOver {
        handOver(confirmed: confirmedVersion, silent: restart != .whileWatched, reopens: restart != .none)
    }

    func applyPendingAtStart(arguments: [String]) -> AppUpdateHandOver {
        handOver(confirmed: nil, silent: false, reopens: true, arguments: arguments)
    }

    private func handOver(confirmed: String?, silent: Bool, reopens: Bool, arguments: [String] = []) -> AppUpdateHandOver {
        var asset: UnsafeMutableRawPointer?
        defer { if let asset { library.freeAsset(asset) } }
        return AppUpdateHandOver.of(waiting: { library.updatePendingRestart(pointer, &asset) ? asset : nil },
                                    version: { Self.version(of: $0) }, over: currentVersion, confirmed: confirmed) { asset in
            Self.withCStrings(arguments) { words, count in
                library.waitExitThenApplyUpdates(pointer, asset, silent, reopens, words, count)
            }
        }
    }

    static func withCStrings<Result>(_ texts: [String],
                                     _ body: (UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?, Int) -> Result) -> Result {
        var copies = texts.map { text -> UnsafeMutablePointer<CChar>? in
            let bytes = Array(text.utf8CString)
            let copy = UnsafeMutablePointer<CChar>.allocate(capacity: bytes.count)
            copy.initialize(from: bytes, count: bytes.count)
            return copy
        }
        defer { for copy in copies { copy?.deallocate() } }
        return copies.withUnsafeMutableBufferPointer { body($0.isEmpty ? nil : $0.baseAddress, $0.count) }
    }

    private static func version(of asset: UnsafeMutableRawPointer?) -> String {
        guard let asset,
              let field = asset.load(fromByteOffset: MemoryLayout<UnsafeRawPointer>.stride,
                                     as: UnsafePointer<CChar>?.self) else { return "?" }
        return String(cString: field)
    }

    static func isGitHubRepository(_ feed: String) -> Bool {
        guard let url = URL(string: feed), url.scheme == "https", url.host() == "github.com" else { return false }
        return url.pathComponents.filter { $0 != "/" }.count == 2
    }
}

final class VelopackLibrary: @unchecked Sendable {
    static let fileName = "velopack_libc_win_x64_msvc.dll"
    static let updateError: Int8 = -1
    static let updateAvailable: Int8 = 0
    static let noUpdate: Int8 = 1

    typealias Pointer = UnsafeMutableRawPointer
    typealias OutPointer = UnsafeMutablePointer<Pointer?>
    typealias Free = @convention(c) (Pointer?) -> Void
    typealias NewSourceGitHub = @convention(c) (UnsafePointer<CChar>?, UnsafePointer<CChar>?, Bool) -> Pointer?
    typealias NewUpdateManager = @convention(c) (UnsafePointer<CChar>?, Pointer?, Pointer?, OutPointer?) -> Bool
    typealias NewUpdateManagerWithSource = @convention(c) (Pointer?, Pointer?, Pointer?, OutPointer?) -> Bool
    typealias ManagerString = @convention(c) (Pointer?, UnsafeMutablePointer<CChar>?, Int) -> Int
    typealias CheckForUpdates = @convention(c) (Pointer?, OutPointer?) -> Int8
    typealias Progress = @convention(c) (Pointer?, Int) -> Void
    typealias DownloadUpdates = @convention(c) (Pointer?, Pointer?, Progress?, Pointer?) -> Bool
    typealias PendingRestart = @convention(c) (Pointer?, OutPointer?) -> Bool
    typealias WaitExitThenApply = @convention(c) (Pointer?, Pointer?, Bool, Bool,
                                                  UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?, Int) -> Bool
    typealias LastError = @convention(c) (UnsafeMutablePointer<CChar>?, Int) -> Int
    typealias Hook = @convention(c) (Pointer?, UnsafePointer<CChar>?) -> Void
    typealias SetHook = @convention(c) (Hook?) -> Void
    typealias SetFlag = @convention(c) (Bool) -> Void

    let appRun: Free
    let setAutoApplyOnStartup: SetFlag
    let setHookAfterInstall: SetHook
    let setHookAfterUpdate: SetHook
    let setHookBeforeUninstall: SetHook
    let newSourceGitHub: NewSourceGitHub
    let freeSource: Free
    let newUpdateManager: NewUpdateManager
    let newUpdateManagerWithSource: NewUpdateManagerWithSource
    let freeUpdateManager: Free
    let getCurrentVersion: ManagerString
    let checkForUpdates: CheckForUpdates
    let downloadUpdates: DownloadUpdates
    let updatePendingRestart: PendingRestart
    let waitExitThenApplyUpdates: WaitExitThenApply
    let freeUpdateInfo: Free
    let freeAsset: Free
    let getLastError: LastError

    static let shared: VelopackLibrary? = {
        let places = DWORD(LOAD_LIBRARY_SEARCH_APPLICATION_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32)
        let module = fileName.withCString(encodedAs: UTF16.self) { LoadLibraryExW($0, nil, places) }
        return module.flatMap { VelopackLibrary($0) }
    }()

    private init?(_ module: HMODULE) {
        func load<F>(_ name: String, as _: F.Type) -> F? {
            GetProcAddress(module, name).map { unsafeBitCast($0, to: F.self) }
        }
        guard let appRun = load("vpkc_app_run", as: Free.self),
              let setAutoApplyOnStartup = load("vpkc_app_set_auto_apply_on_startup", as: SetFlag.self),
              let setHookAfterInstall = load("vpkc_app_set_hook_after_install", as: SetHook.self),
              let setHookAfterUpdate = load("vpkc_app_set_hook_after_update", as: SetHook.self),
              let setHookBeforeUninstall = load("vpkc_app_set_hook_before_uninstall", as: SetHook.self),
              let newSourceGitHub = load("vpkc_new_source_github", as: NewSourceGitHub.self),
              let freeSource = load("vpkc_free_source", as: Free.self),
              let newUpdateManager = load("vpkc_new_update_manager", as: NewUpdateManager.self),
              let newUpdateManagerWithSource = load("vpkc_new_update_manager_with_source",
                                                    as: NewUpdateManagerWithSource.self),
              let freeUpdateManager = load("vpkc_free_update_manager", as: Free.self),
              let getCurrentVersion = load("vpkc_get_current_version", as: ManagerString.self),
              let checkForUpdates = load("vpkc_check_for_updates", as: CheckForUpdates.self),
              let downloadUpdates = load("vpkc_download_updates", as: DownloadUpdates.self),
              let updatePendingRestart = load("vpkc_update_pending_restart", as: PendingRestart.self),
              let waitExitThenApplyUpdates = load("vpkc_wait_exit_then_apply_updates", as: WaitExitThenApply.self),
              let freeUpdateInfo = load("vpkc_free_update_info", as: Free.self),
              let freeAsset = load("vpkc_free_asset", as: Free.self),
              let getLastError = load("vpkc_get_last_error", as: LastError.self)
        else { return nil }
        self.appRun = appRun
        self.setAutoApplyOnStartup = setAutoApplyOnStartup
        self.setHookAfterInstall = setHookAfterInstall
        self.setHookAfterUpdate = setHookAfterUpdate
        self.setHookBeforeUninstall = setHookBeforeUninstall
        self.newSourceGitHub = newSourceGitHub
        self.freeSource = freeSource
        self.newUpdateManager = newUpdateManager
        self.newUpdateManagerWithSource = newUpdateManagerWithSource
        self.freeUpdateManager = freeUpdateManager
        self.getCurrentVersion = getCurrentVersion
        self.checkForUpdates = checkForUpdates
        self.downloadUpdates = downloadUpdates
        self.updatePendingRestart = updatePendingRestart
        self.waitExitThenApplyUpdates = waitExitThenApplyUpdates
        self.freeUpdateInfo = freeUpdateInfo
        self.freeAsset = freeAsset
        self.getLastError = getLastError
    }

    var lastError: String {
        string { getLastError($0, $1) }
    }

    func string(_ copy: (UnsafeMutablePointer<CChar>?, Int) -> Int) -> String {
        let length = copy(nil, 0)
        guard length > 0 else { return "" }
        var buffer = [CChar](repeating: 0, count: length + 2)
        _ = buffer.withUnsafeMutableBufferPointer { copy($0.baseAddress, length + 1) }
        return String(cString: buffer)
    }
}
