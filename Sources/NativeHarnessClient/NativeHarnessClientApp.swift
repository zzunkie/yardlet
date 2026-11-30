import AppKit
import SwiftUI
import YardletRemote

private struct YardletSettingsPresentedKey: FocusedValueKey {
    typealias Value = Binding<Bool>
}

private struct YardletCommandPalettePresentedKey: FocusedValueKey {
    typealias Value = Binding<Bool>
}

private struct YardletImportPresentedKey: FocusedValueKey {
    typealias Value = Binding<Bool>
}

private struct YardletRefreshFromOtherAppsKey: FocusedValueKey {
    typealias Value = @MainActor () -> Void
}

private struct YardletOtherAppImportPresentedKey: FocusedValueKey {
    typealias Value = Binding<Bool>
}

extension FocusedValues {
    var yardletCommandPalettePresented: Binding<Bool>? {
        get { self[YardletCommandPalettePresentedKey.self] }
        set { self[YardletCommandPalettePresentedKey.self] = newValue }
    }
    var yardletImportPresented: Binding<Bool>? {
        get { self[YardletImportPresentedKey.self] }
        set { self[YardletImportPresentedKey.self] = newValue }
    }
    var yardletOtherAppImportPresented: Binding<Bool>? {
        get { self[YardletOtherAppImportPresentedKey.self] }
        set { self[YardletOtherAppImportPresentedKey.self] = newValue }
    }

    /// File › Refresh from the Claude App and Codex; nil while a pass runs.
    var yardletRefreshFromOtherApps: (@MainActor () -> Void)? {
        get { self[YardletRefreshFromOtherAppsKey.self] }
        set { self[YardletRefreshFromOtherAppsKey.self] = newValue }
    }
    var yardletSettingsPresented: Binding<Bool>? {
        get { self[YardletSettingsPresentedKey.self] }
        set { self[YardletSettingsPresentedKey.self] = newValue }
    }
}

private struct YardletSettingsCommands: Commands {
    @FocusedBinding(\.yardletSettingsPresented) private var isPresentingSettings
    @FocusedBinding(\.yardletCommandPalettePresented) private var isPresentingCommandPalette
    @FocusedBinding(\.yardletImportPresented) private var isPresentingImport
    @FocusedBinding(\.yardletOtherAppImportPresented) private var isPresentingOtherAppImport
    @FocusedValue(\.yardletRefreshFromOtherApps) private var refreshFromOtherApps

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button(L10n.string("Settings…")) {
                isPresentingSettings = true
            }
            .keyboardShortcut(MacShortcut.settings.menuBinding)
            .disabled(isPresentingSettings == nil)
        }
        CommandGroup(after: .newItem) {
            Button(L10n.string("Search tasks and commands")) {
                isPresentingCommandPalette = true
            }
            .keyboardShortcut(MacShortcut.palette.menuBinding)
            .disabled(isPresentingCommandPalette == nil)
            Button(L10n.string("Import conversation…")) {
                isPresentingImport = true
            }
            .disabled(isPresentingImport == nil)
            Button(L10n.string("Import Conversations from Other Apps…")) {
                isPresentingOtherAppImport = true
            }
            .disabled(isPresentingOtherAppImport == nil)
            Button(L10n.string("Refresh from the Claude App and Codex")) {
                refreshFromOtherApps?()
            }
            .disabled(refreshFromOtherApps == nil)
        }
    }
}

/// Yardlet › Install Update…, one action from the app. The scene makes it again each time its body runs;
/// as a closure it was a new environment value each time, so the whole main window was evaluated again
/// with it, and at launch the window published its menu commands twice in one frame ("FocusedValue
/// update tried to update multiple times per frame").
struct YardletInstallUpdateAction: Equatable {
    let install: @MainActor @Sendable () -> Void

    @MainActor func callAsFunction() { install() }

    static func == (lhs: Self, rhs: Self) -> Bool { true }
}

private struct YardletInstallUpdateKey: EnvironmentKey {
    static let defaultValue: YardletInstallUpdateAction? = nil
}

extension EnvironmentValues {
    /// Yardlet › Install Update…, for the places in the window that offer it too (the sidebar's
    /// account menu). Nil where there is no app to install into, as in a test's window.
    var yardletInstallUpdate: YardletInstallUpdateAction? {
        get { self[YardletInstallUpdateKey.self] }
        set { self[YardletInstallUpdateKey.self] = newValue }
    }
}

/// Settings › Language's Relaunch: quits as Quit does and opens Yardlet again once it has exited. Equatable
/// for the reason `YardletInstallUpdateAction` is.
struct YardletRelaunchAction: Equatable {
    let relaunch: @MainActor @Sendable () -> Void

    @MainActor func callAsFunction() { relaunch() }

    static func == (lhs: Self, rhs: Self) -> Bool { true }
}

private struct YardletRelaunchKey: EnvironmentKey {
    static let defaultValue: YardletRelaunchAction? = nil
}

extension EnvironmentValues {
    /// Nil where there is no app to relaunch, as in a test's window.
    var yardletRelaunch: YardletRelaunchAction? {
        get { self[YardletRelaunchKey.self] }
        set { self[YardletRelaunchKey.self] = newValue }
    }
}

private struct YardletUpdateWaitKey: EnvironmentKey {
    static let defaultValue: YardletUpdateWait? = nil
}

private struct YardletSparkleKey: EnvironmentKey {
    static let defaultValue: YardletSparkle? = nil
}

private struct YardletStagedUpdateKey: EnvironmentKey {
    static let defaultValue: YardletStagedUpdate? = nil
}

extension EnvironmentValues {
    /// Sparkle in a public build, for the account menu's Check for Updates… and Settings' switch.
    /// Nil in a development build and where there is no app, as in a test's window.
    var yardletSparkle: YardletSparkle? {
        get { self[YardletSparkleKey.self] }
        set { self[YardletSparkleKey.self] = newValue }
    }
}

extension EnvironmentValues {
    /// An update waiting for tasks to finish, which the account menu shows and cancels as the app
    /// menu does. Nil where there is no app to install into.
    var yardletUpdateWait: YardletUpdateWait? {
        get { self[YardletUpdateWaitKey.self] }
        set { self[YardletUpdateWaitKey.self] = newValue }
    }

    /// A staged build ready to install, for the sidebar's "Restart to update". Nil where there is no
    /// app to install into.
    var yardletStagedUpdate: YardletStagedUpdate? {
        get { self[YardletStagedUpdateKey.self] }
        set { self[YardletStagedUpdateKey.self] = newValue }
    }
}

/// Yardlet > Install Update…: installs a build staged by `scripts/stage-update.sh` and restarts,
/// now or once tasks finish. A build that updates with Sparkle has Check for Updates… there instead.
/// While an update waits for tasks the menu says so and offers Cancel Update.
private struct YardletUpdateCommands: Commands {
    let appDelegate: NativeHarnessClientAppDelegate
    let updateWait: YardletUpdateWait

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            ForEach(YardletUpdateMenu.items(isWaiting: updateWait.isWaiting,
                                            checksForUpdates: appDelegate.sparkle != nil), id: \.self) { item in
                Button(item.title) {
                    switch item {
                    case .install: appDelegate.offerStagedUpdate()
                    case .checkForUpdates: appDelegate.sparkle?.checkForUpdates()
                    case .cancelWaiting: updateWait.cancel()
                    case .waiting: break
                    }
                }
                .disabled(!item.isEnabled || item == .checkForUpdates && appDelegate.sparkle?.canCheckForUpdates != true)
                .help(item.help ?? "")
            }
        }
    }
}

@MainActor
final class NativeHarnessClientAppDelegate: NSObject, NSApplicationDelegate {
    weak var model: AppModel? {
        didSet { openPendingLinks() }
    }
    /// Links and HTML files opened with Yardlet before the window's model was ready, as when a link launched it.
    private var pendingLinks: [URL] = []
    /// The other Macs this one follows (File › Connect to Mac…), for a `yardlet-remote` link opened with Yardlet.
    var remoteHosts: RemoteHostDirectory? {
        didSet { openPendingLinks() }
    }
    let workActivity = RunningWorkActivity()
    /// The network path, for turns a lost connection cut off (`AppModel.networkPathChanged`).
    let networkWatch = NetworkWatch()
    /// Yardlet's menu bar item, made once the app model is ready.
    var menuBar: MenuBarStatusItem?
    /// A staged build the person chose to install. The installer starts only once quitting is
    /// confirmed, so cancelling the quit leaves the installed app as it is.
    private var updateToInstall: YardletUpdater.Candidate?
    /// Install Update… › Restart When Tasks Finish, waiting for no task to run.
    let updateWait = YardletUpdateWait()
    /// A staged build ready to install, shown in the sidebar and the menu bar menu. It looks only in a
    /// build without Sparkle (started with the window).
    let stagedUpdate = YardletStagedUpdate()
    /// The quit was started by that wait, which never stops a task: a task running when it comes
    /// cancels the quit and the wait goes on.
    private var quitIsForWaitedUpdate = false
    /// Sparkle in a public build; nil in a development build, which keeps Install Update….
    let sparkle = YardletSparkle()
    /// The next quit is the one Sparkle asks for after Install and Relaunch. With tasks running it
    /// waits for them instead of offering to stop them.
    private var quitIsForSparkleRelaunch = false
    /// Sparkle's installer waits for Yardlet to exit to install the update and open it again, from
    /// Install and Relaunch until its update session ends, whichever quit comes.
    private var sparkleRelaunchIsPending = false
    /// The quit is Relaunch's (`relaunch()`): once it has stopped everything, Yardlet opens again.
    private var reopensAfterQuit = false
    /// Test seam for the destructive termination decision. Production leaves this nil and uses
    /// the native warning alert below; tests can exercise Cancel/Quit without presenting a modal.
    var terminationPrompt: (([SessionRecord]) -> Bool)?
    private var isShuttingDown = false
    /// The first main window started the launch work (`NativeHarnessClientApp`'s window task). A main
    /// window opened later, from the Dock once the last one closed or with File › New Window, finds it done.
    var hasStartedLaunch = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        // QA runs launched with `open -g` must not take focus from the person using the Mac, nor show them a window
        // to click. SwiftUI orders the first window in before the launch finishes.
        if QABackground.isOn { QABackground.start() }
        MainThreadHangLog.start()
        // Tabs are the window's own task tabs (`SplitStore.tabs`); macOS's window tabs would add a
        // second kind (View › Show Tab Bar, Window › Merge All Windows) whose tabs all show the
        // same task, since every Yardlet window shows the one selection.
        NSWindow.allowsAutomaticWindowTabbing = false
        // A button's name (`.help`) shows once the pointer rests on it for as long as the Codex app waits for its
        // tooltips, 200 ms, not AppKit's 1.5 s. Registered, so a delay the person set for their Mac still wins and
        // nothing is saved.
        UserDefaults.standard.register(defaults: ["NSInitialToolTipDelay": 200])
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let sparkle {
            sparkle.willRelaunch = { [weak self] in self?.sparkleWillRelaunch() }
            sparkle.updateCycleEnded = { [weak self] in self?.sparkleUpdateEnded() }
            sparkle.start()
        }
        WindowTooltipRelease.start()
        InterfaceZoomCommands.watchAlternateZoomInKey()
#if DEBUG
        PerfBenchFixture.applicationDidFinishLaunching()
#endif
        if QABackground.isOn { return }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// A link or an HTML file another app opened with Yardlet, the person's default browser (`AppModel.openExternalLinks`).
    /// An open main window takes them, so SwiftUI opens no window for them (`handlesExternalEvents(preferring:allowing:)`).
    func application(_ application: NSApplication, open urls: [URL]) {
        pendingLinks += urls.filter { ["http", "https", "file", RemoteProtocol.pairingScheme].contains($0.scheme?.lowercased() ?? "") }
        openPendingLinks()
    }

    private func openPendingLinks() {
        // The default browser's return from a Yardlet account sign-in goes to the sign-in waiting for it
        // (Settings › Yardlet Account); one nothing waits for is dropped, never shown as a connection link.
        for link in pendingLinks where RemoteAccountClient.isSignInCallback(link) {
            model?.remoteControl?.receiveSignInCallback(link)
        }
        pendingLinks.removeAll(where: RemoteAccountClient.isSignInCallback)
        // A connection link for another Mac goes to File › Connect to Mac…, where the person chooses to pair.
        if let remoteHosts {
            for link in pendingLinks where link.scheme?.lowercased() == RemoteProtocol.pairingScheme { remoteHosts.receive(link: link) }
            pendingLinks.removeAll { $0.scheme?.lowercased() == RemoteProtocol.pairingScheme }
        }
        guard let model, !pendingLinks.isEmpty, !pendingLinks.contains(where: { $0.scheme?.lowercased() == RemoteProtocol.pairingScheme })
        else { return }
        let links = pendingLinks
        pendingLinks = []
        model.openExternalLinks(links, elsewhere: { OutsideBrowser.open($0) })
        // As Chrome shows the window it opens a link in: out of the Dock, or opened again once closed. Bringing Yardlet
        // in front is Launch Services' part, as the app that opened the link asked, and brings a hidden Yardlet back with
        // its windows; a window already showing is left as it is, so the window the person types in keeps the keyboard.
        guard !QABackground.isOn, !NSApp.isHidden else { return }
        let windows = NSApp.windows.filter { $0.identifier?.rawValue.hasPrefix("main") == true && $0.canBecomeMain }
        guard !windows.contains(where: { $0.isVisible && !$0.isMiniaturized }) else { return }
        if let window = windows.first(where: \.isMiniaturized) {
            window.deminiaturize(nil)
        } else {
            TaskResourceUsageWindow.reopenMainWindow?()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        model?.composerDrafts.persistNow()
        model?.taskWorkspaces.persistNow()
        model?.splits.persistNow()
        remoteHosts?.persistNow()
        // The process ends when this returns: the state files handed over are written first.
        StateFileWriter.shared.flush()
        model?.sessionTools.keptRunWriter.flush()
        // Keep the native-surface boundary intact even when AppKit terminates without running
        // the asynchronous confirmed-Quit reply path (for example, a normal system shutdown).
        NativeSurfaceResourceRegistry.shared.stopAll()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model else {
            startWhatTheQuitIsFor()
            return .terminateNow
        }

        if isShuttingDown { return .terminateLater }
        // A visual fixture's running tasks are only pictures: quitting it, or logging out, never asks.
        let activeSessions = model.usesVisualFixture ? [] : model.activeLocalSessions
        let isForWaitedUpdate = quitIsForWaitedUpdate
        let isForSparkleRelaunch = quitIsForSparkleRelaunch
        quitIsForWaitedUpdate = false
        quitIsForSparkleRelaunch = false
        if !activeSessions.isEmpty {
            // The update waits for tasks to finish and never stops one: a task that started after
            // the wait last looked cancels this quit, and the wait goes on.
            if isForWaitedUpdate {
                updateToInstall = nil
                reopensAfterQuit = false
                updateWait.keepWaiting()
                return .terminateCancel
            }
            // Sparkle's installer waits for Yardlet to exit, so refusing its quit costs nothing:
            // Yardlet waits for the tasks and then quits on its own.
            if isForSparkleRelaunch {
                reopensAfterQuit = false
                waitForTasks(then: .sparkle)
                return .terminateCancel
            }
            let shouldTerminate = terminationPrompt?(activeSessions) ?? {
                QuitConfirmation(active: activeSessions, continuing: model.tasksContinuingAfterRestart(),
                                 enabledSchedules: model.scheduledTasks.enabledCount)
                    .alert().runModal() == .alertFirstButtonReturn
            }()
            guard shouldTerminate else {
                updateToInstall = nil
                reopensAfterQuit = false
                return .terminateCancel
            }
        }

        isShuttingDown = true
        // Before anything stops: which turns this quit cuts off, for the next launch to continue.
        model.recordWorkForRestart(trigger: updateToInstall == nil && !sparkleRelaunchIsPending ? .quit : .update)
        Task { @MainActor in
            NativeSurfaceResourceRegistry.shared.stopAll()
            await model.remoteControl?.shutdown()
            await model.shutdown()
            startWhatTheQuitIsFor()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func offerStagedUpdate() {
        Task { @MainActor in
            let installed = Bundle.main.bundleURL
            let identifier = Bundle.main.bundleIdentifier
            let result = await Task.detached(priority: .userInitiated) {
                Result<(YardletUpdater.Candidate, makerIsUnknown: Bool), Error> {
                    let candidate = try YardletUpdater.pending(bundleIdentifier: identifier, installedBundle: installed)
                    try YardletUpdater.verifySignature(of: candidate.bundleURL, replacing: installed)
                    return (candidate, YardletUpdater.makerIsUnknown(installed: installed))
                }
            }.value
            let alert: NSAlert
            let candidate: YardletUpdater.Candidate?
            // Asked as the alert opens: a task that started or ended since still counts right.
            let hasRunningTasks = !(model?.activeLocalSessions.isEmpty ?? true)
            switch result {
            case let .failure(error):
                alert = NSAlert()
                alert.messageText = L10n.string("No update to install")
                alert.informativeText = error.localizedDescription
                candidate = nil
            case let .success((value, makerIsUnknown)):
                let date = value.builtAt?.formatted(date: .abbreviated, time: .shortened) ?? "-"
                alert = YardletUpdateOffer.alert(build: value.build ?? "-", date: date, hasRunningTasks: hasRunningTasks,
                                                 makerIsUnknown: makerIsUnknown)
                candidate = value
            }
            // A sheet on the main window stays in front of the task it concerns; a free-standing
            // alert can open behind other apps' windows.
            if !QABackground.isOn { NSApp.activate(ignoringOtherApps: true) }
            let response: NSApplication.ModalResponse
            if let window = NSApp.mainWindow ?? NSApp.windows.first(where: { $0.canBecomeMain && $0.isVisible }) {
                response = await alert.beginSheetModal(for: window)
            } else {
                response = alert.runModal()
            }
            guard let candidate else { return }
            switch YardletUpdateOffer.choice(for: response, hasRunningTasks: hasRunningTasks) {
            case .installNow:
                updateToInstall = candidate
                quitToInstall()
            case .waitForTasks:
                waitForTasks(then: .staged(candidate))
            case .cancel:
                return
            }
        }
    }

    /// The staged build's line in the sidebar and the menu bar menu.
    var stagedUpdateLine: MenuBarMenu.UpdateLine? {
        MenuBarMenu.UpdateLine(ready: stagedUpdate.ready, isWaiting: updateWait.isWaiting)
    }

    private func waitForTasks(then update: YardletUpdateWait.Update) {
        updateWait.start(update, activeTasks: { [weak self] in self?.model?.activeLocalSessions.count ?? 0 },
                         install: { [weak self] chosen in await self?.installWaitedUpdate(chosen) ?? .stop })
    }

    /// Sparkle is about to ask Yardlet to quit, to install its update and open it again.
    func sparkleWillRelaunch() {
        quitIsForSparkleRelaunch = true
        sparkleRelaunchIsPending = true
    }

    /// Sparkle's update session ended without Yardlet quitting for it, as when the installer failed.
    private func sparkleUpdateEnded() {
        quitIsForSparkleRelaunch = false
        sparkleRelaunchIsPending = false
        if updateWait.update == .sparkle { updateWait.cancel() }
    }

    /// The wait found no task running: installs the update, a staged build only if it is still the
    /// one staged.
    private func installWaitedUpdate(_ chosen: YardletUpdateWait.Update) async -> YardletUpdateWait.Outcome {
        guard case let .staged(chosen) = chosen else { return quitForWaitedUpdate(.sparkle) }
        let installed = Bundle.main.bundleURL
        let identifier = Bundle.main.bundleIdentifier
        let staged = await Task.detached(priority: .userInitiated) { () -> YardletUpdater.Candidate? in
            guard let candidate = try? YardletUpdater.pending(bundleIdentifier: identifier, installedBundle: installed),
                  (try? YardletUpdater.verifySignature(of: candidate.bundleURL, replacing: installed)) != nil else { return nil }
            return candidate
        }.value
        guard YardletUpdateWaitPolicy.isStillChosen(chosen, staged: staged) else {
            NSLog("Yardlet stopped waiting to update: the staged build is no longer the one chosen")
            return .stop
        }
        return quitForWaitedUpdate(.staged(chosen))
    }

    /// Quits to install `chosen` if no task runs now; otherwise the wait goes on. Sparkle's
    /// installer, already waiting, installs its update once Yardlet has exited.
    func quitForWaitedUpdate(_ chosen: YardletUpdateWait.Update) -> YardletUpdateWait.Outcome {
        guard model?.activeLocalSessions.isEmpty ?? true else { return .keepWaiting }
        if case let .staged(candidate) = chosen { updateToInstall = candidate }
        quitIsForWaitedUpdate = true
        quitToInstall()
        return .quitting
    }

    /// Asks AppKit to quit. Quitting waits in a nested run loop for `model.shutdown()`, which runs
    /// on the main queue. Called from a main-queue block (a task, or `DispatchQueue.main.async`),
    /// the queue cannot drain until that block returns, so nothing ever answers. A run-loop timer
    /// calls it outside the main queue, the way choosing Quit from the menu does. Tests replace it.
    var requestTermination: @MainActor () -> Void = {
        NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0)
    }

    private func quitToInstall() {
        requestTermination()
    }

    /// Quits through the same path as Quit, which asks about running tasks, and opens Yardlet again once
    /// it has exited, as the restart after an update does: drafts, windows and the turns the quit cuts
    /// off come back the same way.
    func relaunch() {
        Task { @MainActor in
            // AppKit does not quit while a window shows a sheet, and Relaunch is chosen in Settings' sheet,
            // which closes first.
            let deadline = ContinuousClock.now + .seconds(2)
            while NSApp.windows.contains(where: { $0.attachedSheet != nil }) {
                guard ContinuousClock.now < deadline else { return }
                try? await Task.sleep(for: .milliseconds(20))
            }
            reopensAfterQuit = true
            requestTermination()
        }
    }

    /// Starts what the quit was chosen for: the staged build's installer, which opens Yardlet again
    /// itself, or Relaunch's reopener.
    private func startWhatTheQuitIsFor() {
        let reopens = reopensAfterQuit
        reopensAfterQuit = false
        guard updateToInstall != nil else {
            guard reopens else { return }
            do {
                try YardletUpdater.launchReopener(target: Bundle.main.bundleURL, processID: ProcessInfo.processInfo.processIdentifier)
            } catch {
                NSLog("Yardlet could not arrange to open again: %@", error.localizedDescription)
            }
            return
        }
        updateToInstall = nil
        do {
            try YardletUpdater.launchInstaller(target: Bundle.main.bundleURL, processID: ProcessInfo.processInfo.processIdentifier)
        } catch {
            NSLog("Yardlet update installer could not start: %@", error.localizedDescription)
        }
    }
}

@main
struct NativeHarnessClientApp: App {
    @NSApplicationDelegateAdaptor(NativeHarnessClientAppDelegate.self) private var appDelegate
    @State private var model = AppModel.live()
    /// The other Macs this one follows, each in a window of its own; nothing connects until one opens.
    @State private var remoteHosts = RemoteHostDirectory.live()

    var body: some Scene {
        // A fixed scene ID keeps SwiftUI's own saved window frame from depending on the root view's type.
        WindowGroup(id: "main") { [model] in
            YardletWindowPreferences(usesVisualFixture: model.usesVisualFixture) {
                mainContent
                    .frame(minWidth: 760, minHeight: 560)
                    .background {
                        // Fixture windows take an exact size and must not replace the person's saved frame.
                        if !model.usesVisualFixture { MainWindowFrameAutosave() }
                    }
                    .ignoresSafeArea(.container, edges: .top)
                    .imageViewerHost()
                    .modifier(RemoteWindowOpening(directory: model.usesVisualFixture ? nil : remoteHosts))
            }
                // A link another app opens with Yardlet goes to a tab of the window's task (`application(_:open:)`): an
                // open window takes it, where SwiftUI would otherwise open a window for each one. A link that launches
                // Yardlet still gets the first window.
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
                .environment(\.yardletInstallUpdate, YardletInstallUpdateAction { [appDelegate] in appDelegate.offerStagedUpdate() })
                .environment(\.yardletRelaunch, YardletRelaunchAction { [appDelegate] in appDelegate.relaunch() })
                .environment(\.yardletUpdateWait, appDelegate.updateWait)
                .environment(\.yardletSparkle, appDelegate.sparkle)
                .environment(\.yardletStagedUpdate, appDelegate.stagedUpdate)
                .environment(\.yardletReportProblem, reportProblem)
                .environment(\.yardletSendFeedback, sendFeedback)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    model.resourceMonitor.setApplicationActive(true)
                    model.pullRequests.setApplicationActive(true)
                    appDelegate.stagedUpdate.checkNow()
                    // The person may have changed Yardlet's badge setting in System Settings.
                    Task { await model.refreshNotificationPermission() }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                    model.resourceMonitor.setApplicationActive(false)
                    model.pullRequests.setApplicationActive(false)
                }
                .task {
                    // Every main window runs this as it opens, and the launch is the first one's: run again,
                    // it would read the index again and take every turn running now for one the last quit
                    // cut off.
                    guard !appDelegate.hasStartedLaunch else { return }
                    appDelegate.hasStartedLaunch = true
                    // Clean saved addresses before restoring the first task or opening its browser.
                    if !model.usesVisualFixture { await BrowserFilledValueCleanup.runAtLaunch() }
                    // The agent tools' connector settings, read off the main thread, come first, so the
                    // wiring below still runs without a pause.
                    await MacAgentToolService.prepare()
                    appDelegate.model = model
                    if !model.usesVisualFixture {
                        appDelegate.remoteHosts = remoteHosts
                        model.followRemoteHosts(remoteHosts)
                    }
                    if !model.usesVisualFixture, appDelegate.workActivity.lidHelper == nil {
                        let lidHelper = LidSleepHelper.live()
                        if Clamshell.hasLid() {
                            model.lidSleepHelper = lidHelper
                            appDelegate.workActivity.lidHelper = lidHelper
                        } else {
                            // Nothing to close, so no setting; a helper an earlier run registered is removed.
                            lidHelper.turnOff()
                        }
                    }
                    if !model.usesVisualFixture, model.launchAtLogin == nil {
                        model.launchAtLogin = .live()
                    }
                    appDelegate.workActivity.follow(model)
                    if !model.usesVisualFixture, appDelegate.menuBar == nil {
                        appDelegate.menuBar = MenuBarStatusItem.live(
                            model: model, update: { [appDelegate] in appDelegate.stagedUpdateLine },
                            installUpdate: { [appDelegate] in appDelegate.offerStagedUpdate() })
                    }
                    // Sparkle shows its own window for an update; a fixture or QA run never shows the
                    // person's staged build.
                    if !model.usesVisualFixture, !QABackground.isOn, appDelegate.sparkle == nil {
                        appDelegate.stagedUpdate.start()
                    }
                    model.agentTools = MacAgentToolService.shared.broker
                    // The agent's first browser call finds the tabs the task's side panel saved.
                    MacAgentToolService.shared.tabs.prepareSession = { [weak model] id in
                        _ = model?.taskWorkspaces.state(for: id)
                    }
                    MacAgentToolService.shared.broker.suggestions = model
                    MacAgentToolService.shared.broker.sessions = model
                    MacAgentToolService.shared.broker.schedules = model
                    MacAgentToolService.shared.broker.approvals = model
                    MacAgentToolService.shared.broker.simulators = model
                    // The simulator tools come and go with the platforms the Simulator switch finds usable.
                    model.simulators.onOffersDevicesChanged = { [weak broker = MacAgentToolService.shared.broker] in
                        broker?.toolsMayHaveChanged()
                    }
                    MacAgentToolService.shared.broker.handoffs = model
                    // The settings tools change the vault's and Sparkle's switches as Settings does.
                    model.settingsVault = MacAgentToolService.shared.vault
                    if let sparkle = appDelegate.sparkle {
                        model.settingsUpdateChecks = YardletSettingSwitch(get: { sparkle.checksAutomatically },
                                                                          set: { sparkle.checksAutomatically = $0 })
                    }
                    // A browser tab waiting on the person marks its task, tells them once, and waits in its tab.
                    model.followBrowserWaits(of: MacBrowserHost.shared.client)
#if DEBUG
                    BrowserHostQAFixture.model = model
#endif
                    MacAgentToolService.shared.broker.isTaskInTurn = { [weak model] in model?.isInTurn($0) ?? false }
                    MacAgentToolService.shared.broker.callerProcessCheck = { [weak model] session, process in
                        guard let roots = model?.agentToolHarnessProcesses(for: session) else { return true }
                        guard let process else { return false }
                        return MacAgentToolService.process(process, descendsFromAnyOf: roots)
                    }
                    if !model.usesVisualFixture {
                        // A finished subagent's conversation is kept with its task in Yardlet's own folder.
                        model.sessionTools.runDirectory = FileManager.default.homeDirectoryForCurrentUser
                            .appending(path: YardletProduct.storageDirectoryName, directoryHint: .isDirectory)
                            .appending(path: "agent-runs", directoryHint: .isDirectory)
                    }
                    // A visual fixture may have put its own in place already.
                    if model.connectorCenter == nil { model.connectorCenter = MacAgentToolService.shared.connectors }
                    model.connectorCenter?.googleWorkspaceResponder = { [weak model] in model?.googleWorkspaceResponder(for: $0) }
                    if !model.usesVisualFixture {
                        // A new task's browser profile starts from the task that started it; a task's
                        // profile goes with it. One the person moved under another task starts its own.
                        MacBrowserHost.shared.profiles.parentOf = { [weak model] id in
                            model?.store.sessions.first(where: { $0.id == id })?.startedFromTaskID
                        }
                        MacBrowserHost.shared.keptTasks = { [weak model] in
                            guard let model, model.hasRestoredIndex else { return nil }
                            // A subagent's tabs are under its own ID while it runs.
                            let running = model.sessionTools.runs.values.filter { !$0.state.isFinished }.map(\.id)
                            return Set(model.store.sessions.map(\.id)).union(running)
                        }
                    }
                    MacAgentToolService.shared.vault.describeTask = { [weak model] in model?.vaultTaskDescription($0) }
                    MacAgentToolService.shared.vault.notify = { [weak model] title, body, sessionID in
                        Task { await model?.postVaultNotification(title: title, body: body, sessionID: sessionID) }
                    }
                    // Settings lists each account's own servers, read-only, and offers them for import.
                    MacAgentToolService.shared.connectors.setNativeHomes { [weak model] in
                        NativeMCPHome.all(connections: model?.connections.connections ?? [])
                    }
                    // Yardlet instructions reach every launch from the first restored task on.
                    if !model.usesVisualFixture, model.yardletInstructions == nil {
                        model.yardletInstructions = YardletInstructionsStore.live()
                    }
                    // The routing ledger records from the first restored task on, while its switch is on.
                    if !model.usesVisualFixture, model.routingEvaluation == nil {
                        model.routingEvaluation = RoutingEvaluationStore.live()
                    }
#if DEBUG
                    MacAgentToolService.shared.writeQALaunchIfRequested()
                    MacAgentToolService.shared.runConnectorQAIfRequested()
                    if model.usesVisualFixture {
                        WindowTabsKeyQA.runIfRequested(model: model)
                        ShowcaseFixture.install(in: model)
                        PerfBenchFixture.install(in: model)
                    }
#endif
                    // The newest install of each harness the person chose no runtime for, read off
                    // the main thread; only files changed since the last launch run `--version`.
                    // Launch work that starts a harness runtime waits for it: a runtime started
                    // before it, from the versions an earlier launch read, would be an older install
                    // kept for the rest of the session.
                    let newestRuntimes = Task { await model.runtimeSelections.findNewest() }
                    await model.restoreIndex()
                    // What follows reads the restored tasks against what is kept beside them, so none of it
                    // runs on a list that failed to load: it would take every saved task for gone.
                    if !model.usesVisualFixture, model.hasRestoredIndex {
                        // Archived and deleted tasks' browser profiles go before the host opens any, with what the
                        // last quit cut short of deleting them, and idle profiles' caches; again every few hours.
                        MacBrowserHost.shared.startProfileMaintenance()
                        // What the last quit cut off continues alongside the rest of the launch.
                        Task {
                            await newestRuntimes.value
                            await model.continueWorkInterruptedByRestart()
                        }
                        // Idle tasks' runtimes end while the memory saver is on, and resume at the next message.
                        model.startHarnessMemorySaver()
                        model.followClaudeContextLimit()
                        // And what a lost connection cuts off, once the network is back.
                        appDelegate.networkWatch.start(reporting: model)
                        model.startRoutingEvaluationLoop()
                        model.resourceMonitor.setApplicationActive(NSApp.isActive)
                        model.resourceMonitor.start()
                        model.pullRequests.setApplicationActive(NSApp.isActive)
                        model.startPullRequestLookups()
                        // Scheduled tasks run while Yardlet is open; one missed meanwhile runs once now.
                        Task {
                            await newestRuntimes.value
                            model.startScheduledTasks()
                            // Claude Code tasks on a nearly spent account move to one with room.
                            model.startAccountMoves()
                        }
                        await model.refreshNotificationPermission()
                        // The dots last opened are watched for new messages while their setting is on.
                        if !QABackground.isOn { model.startPersonalAgentWatch() }
                        // The mailbox follows its setting and the connected mail accounts.
                        if !QABackground.isOn { model.startMailbox() }
                        // The calendar follows its setting and the connected calendar accounts.
                        if !QABackground.isOn { model.startCalendar() }
                        // The simulator panel follows Settings › General › Simulator. A QA copy keeps the devices it
                        // starts in memory, so it never stops the ones the person's Yardlet started.
                        model.startSimulators(defaults: model.preferences)
                        // Token counting follows Settings › Usage; a visual fixture counts nothing of this Mac's.
                        if !QABackground.isOn, !model.usesVisualFixture {
                            model.startTokenUsage(defaults: model.preferences, watch: TokenUsageWatcher.watch)
                        }
                        await model.linkTasksStartedInTheClaudeAppOnce()
                        // The Claude app's and Codex's lists, now that the index is loaded.
                        Task {
                            await newestRuntimes.value
                            await model.followSessionListsIfDue()
                        }
                        // The phone remote listens only once the person turns it on in Settings.
                        if model.remoteControl == nil {
                            let remote = RemoteControlService.live(model: model)
                            model.remoteControl = remote
                            await remote.start()
                        }
                        // Checks the harness CLIs now and every six hours (Settings › CLI Updates).
                        if model.cliUpdates == nil {
                            let updates = CLIUpdateCenter.live(model: model)
                            model.cliUpdates = updates
                            updates.start()
                        }
                    }
#if DEBUG
                    if model.usesVisualFixture,
                       let argument = CommandLine.arguments.first(where: { $0.hasPrefix("--ui-fixture-window=") }) {
                        let parts = argument.dropFirst("--ui-fixture-window=".count).split(separator: "x")
                        if parts.count == 2, let width = Double(parts[0]), let height = Double(parts[1]),
                           (760...1800).contains(width), (560...1200).contains(height) {
                            if let window = NSApp.windows.first(where: { $0.canBecomeMain }) {
                                window.setContentSize(NSSize(width: width, height: height))
                                // Wholly on the screen, so a capture of the display holds all of it.
                                window.center()
                            }
                        }
                    }
#endif
                }
        }
        .windowStyle(.hiddenTitleBar)
        .commands {
            YardletSettingsCommands()
            YardletUpdateCommands(appDelegate: appDelegate, updateWait: appDelegate.updateWait)
            YardletTaskCommands()
            InterfaceZoomCommands()
            YardletWindowLayerCommands()
            YardletTabCommands()
            YardletConversationFindCommands()
            TaskResourceUsageCommands()
            RemoteHostCommands(directory: remoteHosts)
            YardletHelpCommands(report: reportProblem, sendFeedback: sendFeedback)
        }

        // Another Mac's Yardlet, one window per host (File › Connect to Mac…).
        WindowGroup(L10n.string("Remote Mac"), id: RemoteHostWindow.sceneID, for: String.self) { $hostID in
            YardletWindowPreferences(usesVisualFixture: model.usesVisualFixture) {
                RemoteHostWindow(hostID: hostID, directory: remoteHosts, onOpenLocalSettings: RemoteLocalSettingsAction {
                    model.isSettingsRequested = true
                    if !TaskResourceUsageWindow.bringMainWindowForward() { TaskResourceUsageWindow.reopenMainWindow?() }
                })
                .imageViewerHost()
                // Its error cards report a remote task; this Mac sends the note.
                .environment(\.yardletFeedbackSurface, .remoteTask)
                .environment(\.yardletSendFeedback, sendFeedback)
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1180, height: 780)
        .handlesExternalEvents(matching: [])
        .commandsRemoved()

        Window(L10n.string("Connect to Mac"), id: RemoteConnectWindow.sceneID) {
            YardletWindowPreferences(usesVisualFixture: model.usesVisualFixture, appliesInterfaceSize: false) {
                RemoteConnectWindow(directory: remoteHosts, service: model.remoteControl)
            }
        }
        .windowResizability(.contentSize)
        .handlesExternalEvents(matching: [])
        .commandsRemoved()

        Window(L10n.string("Task Resource Usage"), id: TaskResourceUsageWindow.sceneID) {
            YardletWindowPreferences(usesVisualFixture: model.usesVisualFixture, appliesInterfaceSize: false) {
                TaskResourceUsageWindow(monitor: model.resourceMonitor) { taskID in
                    model.revealTask(taskID)
                    TaskResourceUsageWindow.bringMainWindowForward()
                }
            }
        }
        .defaultSize(width: 720, height: 360)
        .handlesExternalEvents(matching: [])
        .commandsRemoved()
    }

    /// Help › Send Feedback…, the sidebar's Feedback and an error card's Send problem report. A visual
    /// fixture opens nothing.
    private var sendFeedback: YardletSendFeedbackAction? {
        model.usesVisualFixture ? nil : .presenting
    }

    /// Help › Report a Problem…, and the same form from an error card.
    private var reportProblem: YardletReportProblemAction {
        .opening(runtimeSelections: model.runtimeSelections)
    }

    @ViewBuilder
    private var mainContent: some View {
#if DEBUG
        if model.usesVisualFixture && CommandLine.arguments.contains("--ui-fixture=inline-output") {
            InlineOutputReadingFixtureView()
        } else if model.usesVisualFixture && CommandLine.arguments.contains("--ui-fixture=codex-reading") {
            CodexReadingFixtureView()
        } else if model.usesVisualFixture && CommandLine.arguments.contains("--ui-fixture=reading") {
            TranscriptReadingFixtureView()
        } else if model.usesVisualFixture && CommandLine.arguments.contains("--ui-fixture=home") {
            NewTaskHomeFixtureView()
        } else {
            MainWindow(model: model)
        }
#else
        MainWindow(model: model)
#endif
    }
}

/// A window's content in the appearance and interface size Settings chose. They are read here, not
/// in the app's scene: a scene holding them is rebuilt, with its windows' roots and the menu bar's
/// commands, whenever they change. Here a change applies new values to the same content.
struct YardletWindowPreferences<Content: View>: View {
    let usesVisualFixture: Bool
    var appliesInterfaceSize = true
    @ViewBuilder let content: Content
    @AppStorage(YardletPreferenceKeys.appearance) private var appearanceRawValue =
        YardletAppearancePreference.system.rawValue
    @AppStorage(MacColorTheme.key) private var themeData = Data()
    @AppStorage(YardletPreferenceKeys.accent) private var accent = YardletAccentPreference.system
    @AppStorage(YardletPreferenceKeys.interfaceSize) private var interfaceSizeRawValue =
        YardletInterfaceSizePreference.standard.rawValue
    @AppStorage(InterfaceZoom.key) private var zoom = 1.0
    @AppStorage(CodeFontPreference.nameKey) private var codeFontName = ""
    @AppStorage(CodeFontPreference.sizeKey) private var codeFontSize = String(CodeFontPreference.standardSize)

    var body: some View {
        if appliesInterfaceSize {
            content
                .modifier(MacThemeContent(theme: effectiveTheme))
                .preferredColorScheme(effectiveColorScheme)
                .environment(\.yardletInterfaceScale, effectiveInterfaceSize.scale * effectiveZoom)
                .environment(\.yardletCodeFont, effectiveCodeFont)
                .dynamicTypeSize(effectiveInterfaceSize.dynamicTypeSize)
        } else {
            content
                .modifier(MacThemeContent(theme: effectiveTheme))
                .preferredColorScheme(effectiveColorScheme)
                .environment(\.yardletCodeFont, effectiveCodeFont)
        }
    }

    private var effectiveTheme: MacColorTheme {
        usesVisualFixture ? MacColorTheme() : MacColorTheme.read(themeData, legacy: accent)
    }

    /// A visual fixture draws in the standard code font, as in the standard interface size.
    private var effectiveCodeFont: YardletCodeFont {
        guard !usesVisualFixture else { return .standard }
        return YardletCodeFont(name: codeFontName, points: CodeFontPreference.size(codeFontSize))
    }

    private var fixtureColorScheme: ColorScheme? {
#if DEBUG
        VisualFixtureAppearance.requested()?.colorScheme
#else
        nil
#endif
    }

    private var effectiveColorScheme: ColorScheme? {
        fixtureColorScheme
            ?? YardletAppearancePreference(rawValue: appearanceRawValue)?.colorScheme
    }

    private var effectiveInterfaceSize: YardletInterfaceSizePreference {
#if DEBUG
        if usesVisualFixture,
           let argument = CommandLine.arguments.first(where: { $0.hasPrefix("--ui-fixture-interface-size=") }),
           let size = YardletInterfaceSizePreference(rawValue: String(argument.dropFirst("--ui-fixture-interface-size=".count))) {
            return size
        }
#endif
        guard !usesVisualFixture else { return .standard }
        return YardletInterfaceSizePreference(rawValue: interfaceSizeRawValue) ?? .standard
    }

    /// View › Zoom In and Zoom Out on top of the interface size. A visual fixture draws at 100%, as in the
    /// standard interface size.
    private var effectiveZoom: CGFloat {
#if DEBUG
        if usesVisualFixture,
           let argument = CommandLine.arguments.first(where: { $0.hasPrefix("--ui-fixture-interface-zoom=") }),
           let level = Double(argument.dropFirst("--ui-fixture-interface-zoom=".count)) {
            return InterfaceZoom.level(level)
        }
#endif
        return usesVisualFixture ? 1 : InterfaceZoom.level(zoom)
    }
}
