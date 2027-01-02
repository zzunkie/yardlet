import AppKit
import SwiftUI
import YardletAgentTools
import YardletRemote

private struct YardletPresentSettingsKey: FocusedValueKey {
    typealias Value = WindowCommand
}

private struct YardletPresentCommandPaletteKey: FocusedValueKey {
    typealias Value = WindowCommand
}

private struct YardletPresentImportKey: FocusedValueKey {
    typealias Value = WindowCommand
}

private struct YardletRefreshFromOtherAppsKey: FocusedValueKey {
    typealias Value = WindowCommand
}

private struct YardletPresentOtherAppImportKey: FocusedValueKey {
    typealias Value = WindowCommand
}

extension FocusedValues {
    var yardletPresentCommandPalette: WindowCommand? {
        get { self[YardletPresentCommandPaletteKey.self] }
        set { self[YardletPresentCommandPaletteKey.self] = newValue }
    }
    var yardletPresentImport: WindowCommand? {
        get { self[YardletPresentImportKey.self] }
        set { self[YardletPresentImportKey.self] = newValue }
    }
    var yardletPresentOtherAppImport: WindowCommand? {
        get { self[YardletPresentOtherAppImportKey.self] }
        set { self[YardletPresentOtherAppImportKey.self] = newValue }
    }

    var yardletRefreshFromOtherApps: WindowCommand? {
        get { self[YardletRefreshFromOtherAppsKey.self] }
        set { self[YardletRefreshFromOtherAppsKey.self] = newValue }
    }
    var yardletPresentSettings: WindowCommand? {
        get { self[YardletPresentSettingsKey.self] }
        set { self[YardletPresentSettingsKey.self] = newValue }
    }
}

private struct YardletSettingsCommands: Commands {
    let openLocalSettings: @MainActor () -> Void
    @FocusedValue(\.yardletPresentSettings) private var presentSettings
    @FocusedValue(\.yardletPresentCommandPalette) private var presentCommandPalette
    @FocusedValue(\.yardletPresentImport) private var presentImport
    @FocusedValue(\.yardletPresentOtherAppImport) private var presentOtherAppImport
    @FocusedValue(\.yardletRefreshFromOtherApps) private var refreshFromOtherApps

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button(L10n.string("Settings…")) {
                if let presentSettings { presentSettings() } else if NewDesign.isOn { openLocalSettings() }
            }
            .keyboardShortcut(MacShortcut.settings.menuBinding)
            .disabled(presentSettings == nil && !NewDesign.isOn)
        }
        CommandGroup(after: .newItem) {
            Button(L10n.string("Search tasks and commands")) {
                presentCommandPalette?()
            }
            .keyboardShortcut(MacShortcut.palette.menuBinding)
            .disabled(presentCommandPalette == nil)
            Button(L10n.string("Import conversation…")) {
                presentImport?()
            }
            .disabled(presentImport == nil)
            Button(L10n.string("Import Conversations from Other Apps…")) {
                presentOtherAppImport?()
            }
            .disabled(presentOtherAppImport == nil)
            Button(L10n.string("Refresh from the Claude App and Codex")) {
                refreshFromOtherApps?()
            }
            .disabled(refreshFromOtherApps == nil)
        }
    }
}

struct YardletInstallUpdateAction: Equatable {
    let install: @MainActor @Sendable () -> Void

    @MainActor func callAsFunction() { install() }

    static func == (lhs: Self, rhs: Self) -> Bool { true }
}

private struct YardletInstallUpdateKey: EnvironmentKey {
    static let defaultValue: YardletInstallUpdateAction? = nil
}

extension EnvironmentValues {
    var yardletInstallUpdate: YardletInstallUpdateAction? {
        get { self[YardletInstallUpdateKey.self] }
        set { self[YardletInstallUpdateKey.self] = newValue }
    }
}

struct YardletRelaunchAction: Equatable {
    let relaunch: @MainActor @Sendable () -> Void

    @MainActor func callAsFunction() { relaunch() }

    static func == (lhs: Self, rhs: Self) -> Bool { true }
}

private struct YardletRelaunchKey: EnvironmentKey {
    static let defaultValue: YardletRelaunchAction? = nil
}

extension EnvironmentValues {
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
    var yardletSparkle: YardletSparkle? {
        get { self[YardletSparkleKey.self] }
        set { self[YardletSparkleKey.self] = newValue }
    }
}

extension EnvironmentValues {
    var yardletUpdateWait: YardletUpdateWait? {
        get { self[YardletUpdateWaitKey.self] }
        set { self[YardletUpdateWaitKey.self] = newValue }
    }

    var yardletStagedUpdate: YardletStagedUpdate? {
        get { self[YardletStagedUpdateKey.self] }
        set { self[YardletStagedUpdateKey.self] = newValue }
    }
}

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
                .disabled(!item.isEnabled(canCheckForUpdates: appDelegate.sparkle?.canCheckForUpdates == true))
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
    private var pendingLinks: [URL] = []
    var remoteHosts: RemoteHostDirectory? {
        didSet {
            followSleep()
            openPendingLinks()
        }
    }
    private var sleepObservers: [NSObjectProtocol] = []
    let workActivity = RunningWorkActivity()
    let networkWatch = NetworkWatch()
    var menuBar: MenuBarStatusItem?
    private var updateToInstall: YardletUpdater.Candidate?
    let updateWait = YardletUpdateWait()
    let stagedUpdate = YardletStagedUpdate()
    private var quitIsForWaitedUpdate = false
    let sparkle = YardletSparkle()
    var activeCounter: ActiveCounter?
    private var sparkleRelaunchIsPending = false
    private var reopensAfterQuit = false
    var terminationPrompt: (([SessionRecord]) -> Bool)?
    var sparkleUpdatePrompt: (([SessionRecord]) -> YardletUpdateOffer)?
    private var isShuttingDown = false
    private var isPromptingForTermination = false
    var hasStartedLaunch = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        if QABackground.isOn { QABackground.start() }
        MainThreadHangLog.start()
        NSWindow.allowsAutomaticWindowTabbing = false
        UserDefaults.standard.register(defaults: ["NSInitialToolTipDelay": 200])
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let sparkle {
            sparkle.willRelaunch = { [weak self] in self?.sparkleWillRelaunch() }
            sparkle.updateCycleEnded = { [weak self] in self?.sparkleUpdateEnded() }
            sparkle.start()
        }
        AttachmentCheck.redrawsPictures(with: AttachmentPictures.redraw)
        WindowTooltipRelease.start()
        MacDeskPresence.install()
        InterfaceZoomCommands.watchAlternateZoomInKey()
#if DEBUG
        PerfBenchFixture.applicationDidFinishLaunching()
#endif
        if QABackground.isOn { return }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func followSleep() {
        let center = NSWorkspace.shared.notificationCenter
        for observer in sleepObservers { center.removeObserver(observer) }
        sleepObservers = []
        guard remoteHosts != nil else { return }
        sleepObservers = [
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.remoteHosts?.pauseAutoConnect()
                    self?.model?.scheduledTasks.computerSleeps()
                }
            },
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.remoteHosts?.wakeAutoConnect()
                    self?.model?.scheduledTasks.computerWoke()
                }
            },
        ]
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        pendingLinks += urls.filter { ["http", "https", "file", RemoteProtocol.pairingScheme].contains($0.scheme?.lowercased() ?? "") }
        openPendingLinks()
    }

    private func openPendingLinks() {
        for link in pendingLinks where RemoteAccountClient.isSignInCallback(link) {
            model?.remoteControl?.receiveSignInCallback(link)
        }
        pendingLinks.removeAll(where: RemoteAccountClient.isSignInCallback)
        if let remoteHosts {
            for link in pendingLinks where link.scheme?.lowercased() == RemoteProtocol.pairingScheme { remoteHosts.receive(link: link) }
            pendingLinks.removeAll { $0.scheme?.lowercased() == RemoteProtocol.pairingScheme }
        }
        guard let model, !pendingLinks.isEmpty, !pendingLinks.contains(where: { $0.scheme?.lowercased() == RemoteProtocol.pairingScheme })
        else { return }
        let links = pendingLinks
        pendingLinks = []
        model.openExternalLinks(links, elsewhere: { OutsideBrowser.open($0) })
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
        model?.splitWindows.persistNow()
        model?.mailbox.putWritingAside()
        MailAttachmentFiles.removeAll()
        remoteHosts?.persistNow()
        StateFileWriter.shared.flush()
        model?.sessionTools.keptRunWriter.flush()
        NativeSurfaceResourceRegistry.shared.stopAll()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model else {
            startWhatTheQuitIsFor()
            return .terminateNow
        }

        if isShuttingDown { return .terminateLater }
        if isPromptingForTermination { return .terminateCancel }
        let activeSessions = model.usesVisualFixture ? [] : model.activeLocalSessions
        let isForWaitedUpdate = quitIsForWaitedUpdate
        let isForSparkleRelaunch = sparkleRelaunchIsPending && quitComesFromUpdater()
        quitIsForWaitedUpdate = false
        let background = model.usesVisualFixture || isForWaitedUpdate ? [] : model.backgroundWorkQuitEnds
        if !activeSessions.isEmpty || !background.isEmpty {
            if isForWaitedUpdate {
                updateToInstall = nil
                reopensAfterQuit = false
                updateWait.keepWaiting()
                return .terminateCancel
            }
            if isForSparkleRelaunch, !activeSessions.isEmpty {
                let choice = promptingForTermination {
                    sparkleUpdatePrompt?(activeSessions) ?? {
                        if !QABackground.isOn { NSApp.activate(ignoringOtherApps: true) }
                        let alert = YardletUpdateOffer.sparkleAlert(version: sparkle?.readyVersion, active: activeSessions,
                                                                    continuing: model.tasksContinuingAfterRestart(),
                                                                    background: background)
                        return YardletUpdateOffer.choice(for: alert.runModal(), hasRunningTasks: true)
                    }()
                }
                reopensAfterQuit = false
                switch choice {
                case .installNow:
                    updateWait.cancel()
                case .waitForTasks:
                    waitForTasks(then: .sparkle)
                    return .terminateCancel
                case .cancel:
                    return .terminateCancel
                }
            } else {
                let shouldTerminate = promptingForTermination {
                    terminationPrompt?(activeSessions) ?? {
                        QuitConfirmation(active: activeSessions, continuing: model.tasksContinuingAfterRestart(),
                                         background: background, enabledSchedules: model.scheduledTasks.enabledCount)
                            .alert().runModal() == .alertFirstButtonReturn
                    }()
                }
                guard shouldTerminate else {
                    updateToInstall = nil
                    reopensAfterQuit = false
                    return .terminateCancel
                }
            }
        }

        isShuttingDown = true
        model.followUps.stopForQuit()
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

    private func promptingForTermination<Answer>(_ ask: () -> Answer) -> Answer {
        isPromptingForTermination = true
        defer { isPromptingForTermination = false }
        return ask()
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

    var updateLine: MenuBarMenu.UpdateLine? {
        MenuBarMenu.UpdateLine(ready: stagedUpdate.ready, sparkleVersion: sparkle?.readyVersion, isWaiting: updateWait.isWaiting)
    }

    func offerUpdate() {
        if let sparkle { sparkle.checkForUpdates() } else { offerStagedUpdate() }
    }

    private func waitForTasks(then update: YardletUpdateWait.Update) {
        updateWait.start(update, activeTasks: { [weak self] in self?.model?.activeLocalSessions.count ?? 0 },
                         install: { [weak self] chosen in await self?.installWaitedUpdate(chosen) ?? .stop })
    }

    func sparkleWillRelaunch() {
        sparkleRelaunchIsPending = true
    }

    func sparkleUpdateEnded() {
        sparkleRelaunchIsPending = false
        if updateWait.update == .sparkle { updateWait.cancel() }
    }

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

    func quitForWaitedUpdate(_ chosen: YardletUpdateWait.Update) -> YardletUpdateWait.Outcome {
        guard model?.activeLocalSessions.isEmpty ?? true else { return .keepWaiting }
        if case let .staged(candidate) = chosen { updateToInstall = candidate }
        quitIsForWaitedUpdate = true
        quitToInstall()
        return .quitting
    }

    var requestTermination: @MainActor () -> Void = {
        NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0)
    }

    var quitComesFromUpdater: @MainActor () -> Bool = { YardletSparkle.quitComesFromUpdater() }

    private func quitToInstall() {
        requestTermination()
    }

    func relaunch() {
        Task { @MainActor in
            let deadline = ContinuousClock.now + .seconds(2)
            while NSApp.windows.contains(where: { $0.attachedSheet != nil }) {
                guard ContinuousClock.now < deadline else { return }
                try? await Task.sleep(for: .milliseconds(20))
            }
            reopensAfterQuit = true
            requestTermination()
        }
    }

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
enum YardletMain {
    @MainActor static func main() {
        BrowserHostSelfCheck.runIfRequested()
        NativeHarnessClientApp.main()
    }
}

struct NativeHarnessClientApp: App {
    @NSApplicationDelegateAdaptor(NativeHarnessClientAppDelegate.self) private var appDelegate
    @State private var model = AppModel.live()
    @State private var remoteHosts = RemoteHostDirectory.live()
    @State private var bots: BotCenter?

    var body: some Scene {
        WindowGroup(id: "main") { [model] in
            YardletWindowPreferences(usesVisualFixture: model.usesVisualFixture) {
                mainContent
                    .frame(minWidth: 760, minHeight: 560)
                    .background {
                        if !model.usesVisualFixture { MainWindowFrameAutosave() }
                    }
                    .ignoresSafeArea(.container, edges: .top)
                    .imageViewerHost()
                    .modifier(RemoteWindowOpening(directory: model.usesVisualFixture ? nil : remoteHosts))
            }
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
                .environment(\.yardletInstallUpdate, YardletInstallUpdateAction { [appDelegate] in appDelegate.offerUpdate() })
                .environment(\.yardletRelaunch, YardletRelaunchAction { [appDelegate] in appDelegate.relaunch() })
                .environment(\.yardletUpdateWait, appDelegate.updateWait)
                .environment(\.yardletSparkle, appDelegate.sparkle)
                .environment(\.yardletStagedUpdate, appDelegate.stagedUpdate)
                .environment(\.yardletReportProblem, reportProblem)
                .environment(\.yardletSendFeedback, sendFeedback)
                .environment(\.botCenter, bots)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    model.resourceMonitor.setApplicationActive(true)
                    model.pullRequests.setApplicationActive(true)
                    model.reviewRemotePresence()
                    appDelegate.stagedUpdate.checkNow()
                    Task { await model.refreshNotificationPermission() }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                    model.resourceMonitor.setApplicationActive(false)
                    model.pullRequests.setApplicationActive(false)
                }
                .task {
                    guard !appDelegate.hasStartedLaunch else { return }
                    appDelegate.hasStartedLaunch = true
                    if !model.usesVisualFixture { await BrowserFilledValueCleanup.runAtLaunch() }
                    await MacAgentToolService.prepare()
                    appDelegate.model = model
                    if !model.usesVisualFixture {
                        appDelegate.remoteHosts = remoteHosts
                        model.followRemoteHosts(remoteHosts)
                        remoteHosts.startAutoConnect()
                        remoteHosts.followNetwork(RemoteHostPlatform.current.watchNetwork)
                    }
                    if !model.usesVisualFixture, appDelegate.workActivity.lidHelper == nil {
                        let lidHelper = LidSleepHelper.live()
                        if Clamshell.hasLid() {
                            model.lidSleepHelper = lidHelper
                            appDelegate.workActivity.lidHelper = lidHelper
                        } else {
                            lidHelper.turnOff()
                        }
                    }
                    if !model.usesVisualFixture, model.launchAtLogin == nil {
                        model.launchAtLogin = .live()
                    }
                    appDelegate.workActivity.follow(model)
                    if !model.usesVisualFixture, appDelegate.menuBar == nil {
                        appDelegate.menuBar = MenuBarStatusItem.live(
                            model: model, update: { [appDelegate] in appDelegate.updateLine },
                            installUpdate: { [appDelegate] in appDelegate.offerUpdate() })
                    }
                    if !model.usesVisualFixture, !QABackground.isOn, appDelegate.sparkle == nil {
                        appDelegate.stagedUpdate.start()
                    }
                    if !model.usesVisualFixture, !QABackground.isOn, appDelegate.activeCounter == nil {
                        appDelegate.activeCounter = ActiveCounter.release(
                            version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                            isRelease: YardletSparkle.isConfigured(Bundle.main.infoDictionary))
                        appDelegate.activeCounter?.start()
                    }
                    model.agentTools = MacAgentToolService.shared.broker
                    MacAgentToolService.shared.tabs.prepareSession = { [weak model] id in
                        _ = model?.taskWorkspaces.state(for: id)
                    }
                    MacAgentToolService.shared.broker.suggestions = model
                    MacAgentToolService.shared.broker.sessions = model
                    MacAgentToolService.shared.broker.schedules = model
                    MacAgentToolService.shared.broker.approvals = model
                    MacAgentToolService.shared.broker.simulators = model
                    MacAgentToolService.shared.computerUse.isOn = { [weak model] in
                        ComputerUsePreference.isOn(in: model?.preferences ?? .yardlet)
                    }
                    MacAgentToolService.shared.computerUse.askPerson = { [weak model] card, task in
                        await model?.askPerson(title: card.title, detail: card.detail, actions: card.actions,
                                               callerID: task)
                    }
                    model.simulators.onOffersDevicesChanged = { [weak broker = MacAgentToolService.shared.broker] in
                        broker?.toolsMayHaveChanged()
                    }
                    MacAgentToolService.shared.broker.handoffs = model
                    if !model.usesVisualFixture, MacAgentToolService.shared.externalAgents == nil, !QABackground.isOn
                        || ProcessInfo.processInfo.environment[ExternalAgentToolCatalog.directoryVariable] != nil {
                        MacAgentToolService.shared.makeExternalAgentBridge(host: model)
                    }
                    model.settingsVault = MacAgentToolService.shared.vault
                    if let sparkle = appDelegate.sparkle {
                        model.settingsUpdateChecks = YardletSettingSwitch(get: { sparkle.checksAutomatically },
                                                                          set: { sparkle.checksAutomatically = $0 })
                    }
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
                        model.sessionTools.runDirectory = FileManager.default.homeDirectoryForCurrentUser
                            .appending(path: YardletProduct.storageDirectoryName, directoryHint: .isDirectory)
                            .appending(path: "agent-runs", directoryHint: .isDirectory)
                    }
                    if model.connectorCenter == nil { model.connectorCenter = MacAgentToolService.shared.connectors }
                    model.connectorCenter?.googleWorkspaceResponder = { [weak model] in model?.googleWorkspaceResponder(for: $0) }
                    if !model.usesVisualFixture {
                        model.scheduledTasks.browserProfiles = MacBrowserHost.shared.profiles
                        MacBrowserHost.shared.profiles.parentOf = { [weak model] id in
                            if let parent = model?.store.sessions.first(where: { $0.id == id })?.startedFromTaskID {
                                return parent
                            }
                            return model?.sessionTools.runs[id]?.hostTaskID
                        }
                        MacBrowserHost.shared.keptTasks = { [weak model] in
                            guard let model, model.hasRestoredIndex else { return nil }
                            let running = model.sessionTools.runs.values.filter { !$0.state.isFinished }.map(\.id)
                            return Set(model.store.sessions.map(\.id)).union(running)
                        }
                    }
                    MacAgentToolService.shared.vault.describeTask = { [weak model] in model?.vaultTaskDescription($0) }
                    MacAgentToolService.shared.vault.notify = { [weak model] title, body, sessionID in
                        Task { await model?.postVaultNotification(title: title, body: body, sessionID: sessionID) }
                    }
                    MacAgentToolService.shared.connectors.setNativeHomes { [weak model] in
                        NativeMCPHome.all(connections: model?.connections.connections ?? [])
                    }
                    if !model.usesVisualFixture, model.yardletInstructions == nil {
                        model.yardletInstructions = YardletInstructionsStore.live()
                    }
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
                    let newestRuntimes = Task { await model.runtimeSelections.findNewest() }
                    await model.restoreIndex(waitsForTitles: false)
                    if !model.usesVisualFixture, model.hasRestoredIndex {
                        MacBrowserHost.shared.startProfileMaintenance()
                        let usableRuntimes = Task {
                            await newestRuntimes.value
                            if model.cliUpdates == nil { model.cliUpdates = CLIUpdateCenter.live(model: model) }
                            await model.cliUpdates?.checkCutOffUpdates()
                        }
                        Task {
                            await usableRuntimes.value
                            await model.continueWorkInterruptedByRestart()
                        }
                        model.startHarnessMemorySaver()
                        model.followClaudeContextLimit()
                        appDelegate.networkWatch.start(reporting: model)
                        model.startRoutingEvaluationLoop()
                        model.resourceMonitor.setApplicationActive(NSApp.isActive)
                        model.resourceMonitor.start()
                        model.pullRequests.setApplicationActive(NSApp.isActive)
                        model.startPullRequestLookups()
                        Task {
                            await usableRuntimes.value
                            model.startScheduledTasks()
                            model.startAccountMoves()
                        }
                        await model.refreshNotificationPermission()
                        if !QABackground.isOn { model.startPersonalAgentWatch() }
                        if !QABackground.isOn { model.startMailbox() }
                        if !QABackground.isOn { model.startCalendar() }
                        if NewDesign.isOn, bots == nil { bots = BotCenter.live(model: model) }
                        model.startSimulators(defaults: model.preferences)
                        MacAgentToolService.shared.computerUse.followPreference(in: model.preferences)
                        if !QABackground.isOn, !model.usesVisualFixture {
                            model.startTokenUsage(defaults: model.preferences, watch: TokenUsageWatcher.watch)
                        }
                        await model.linkTasksStartedInTheClaudeAppOnce()
                        Task {
                            await newestRuntimes.value
                            await model.followSessionListsIfDue()
                        }
                        if model.remoteControl == nil {
                            let remote = RemoteControlService.live(model: model)
                            model.remoteControl = remote
                            model.watchShownTasksForPresence()
                            await remote.start()
                        }
                        await usableRuntimes.value
                        model.cliUpdates?.start()
                    }
#if DEBUG
                    if model.usesVisualFixture,
                       let argument = CommandLine.arguments.first(where: { $0.hasPrefix("--ui-fixture-window=") }) {
                        let parts = argument.dropFirst("--ui-fixture-window=".count).split(separator: "x")
                        if parts.count == 2, let width = Double(parts[0]), let height = Double(parts[1]),
                           (760...1800).contains(width), (560...1200).contains(height) {
                            if let window = NSApp.windows.first(where: { $0.canBecomeMain }) {
                                window.setContentSize(NSSize(width: width, height: height))
                                window.center()
                            }
                        }
                    }
#endif
                }
        }
        .windowStyle(.hiddenTitleBar)
        .commands {
            YardletSettingsCommands(openLocalSettings: { [model] in
                LocalSettingsWindow.show(nil, model: model,
                                         services: settingsServices)
            })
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

        WindowGroup(L10n.string("Remote Mac"), id: RemoteHostWindow.sceneID, for: String.self) { $hostID in
            YardletWindowPreferences(usesVisualFixture: model.usesVisualFixture) {
                RemoteHostWindow(hostID: hostID, directory: remoteHosts, onOpenLocalSettings: RemoteLocalSettingsAction {
                    model.isSettingsRequested = true
                    if !TaskResourceUsageWindow.bringMainWindowForward() { TaskResourceUsageWindow.reopenMainWindow?() }
                })
                .imageViewerHost()
                .environment(\.harnessesOnThisComputer, Set(model.runtimeSelections.newTaskDescriptors.map(\.id)))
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

    private var settingsServices: SettingsWindowServices {
        SettingsWindowServices(relaunch: YardletRelaunchAction { [appDelegate] in appDelegate.relaunch() },
                               sparkle: appDelegate.sparkle, sendFeedback: sendFeedback, reportProblem: reportProblem)
    }

    private var sendFeedback: YardletSendFeedbackAction? {
        model.usesVisualFixture ? nil : .presenting
    }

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
