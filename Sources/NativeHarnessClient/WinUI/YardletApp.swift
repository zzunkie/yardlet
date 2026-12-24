import Foundation
import WinSDK
import WinUI
import WinUIApplication

@main
final class YardletApp: XamlApplication {
    private var mainWindow: MainWindow?
    private var updater: WindowsUpdater?
    private var tray: WindowsTrayIcon?
    private var closeToTray: WindowsCloseToTray?
    private var links: WindowsLinkReceiver?
    private var activeCounter: ActiveCounter?
    private var workActivity: WindowsWorkActivity?
    private var quit: AppQuit?

    required init() {
        super.init()
    }

    override class func willStart() {
        let timeZone = WindowsTimeZone.adopt()
        if VelopackStart.isHook(CommandLine.arguments) { VelopackStart.run(appliesWaitingUpdate: false) }
        let start = WindowsSingleCopy.start(link: WindowsLinkProtocol.link(in: CommandLine.arguments))
        if start == .handedOver { ExitProcess(0) }
        if start == .administratorsCopy {
            if let note = start.note { QAEventLog.append(note) }
            WindowsSingleCopy.tellOfAdministratorsCopy()
            ExitProcess(0)
        }
        VelopackStart.run(appliesWaitingUpdate: start == .only)
        MainActor.assumeIsolated {
            QAEventLog.shared.write(timeZone)
            if let note = start.note { QAEventLog.shared.write(note) }
        }
        let note = WindowsAppRuntimeDeployment.ensure(within: WindowsAppRuntimeDeployment.startLimit)
        MainActor.assumeIsolated { QAEventLog.shared.write(note) }
    }

    override func shutDown(exitCode: Int32) {
        let (updater, tray, links) = (updater, tray, links)
        MainActor.assumeIsolated {
            links?.remove()
            tray?.remove()
            updater?.applyOnExit()
        }
        self.links = nil
        let activeCounter = activeCounter
        MainActor.assumeIsolated { activeCounter?.stop() }
        self.activeCounter = nil
        MainActor.assumeIsolated {
            WindowsAgentToolService.shared.shutDown()
            MermaidDiagrams.shared.stop()
            AppBrowser.shared.shutDown()
        }
        self.updater = nil
        workActivity = nil
        let quit = quit
        MainActor.assumeIsolated {
            if quit?.reopens == true { QAEventLog.shared.write("quit: opening again: \(WindowsRelaunch.open())") }
        }
        self.quit = nil
        self.tray = nil
        closeToTray = nil
        mainWindow = nil
    }

    override func launched() {
        let console = WindowsConsole.makeHidden()
        let (window, updater, tray, closeToTray, links, activeCounter, workActivity, quit) = MainActor.assumeIsolated {
            InterfaceFonts.shared.use(ColorTheme.current().font)
            let updater = WindowsUpdater.installed { QAEventLog.shared.write($0) }
            PrivateFeedbackContext.installedVersion = updater?.currentVersion
            let attention = WindowsApplicationAttention()
            let model = AppModel.live(applicationAttention: attention,
                                      browserClient: { AppBrowser.isAvailable ? AppBrowser.shared.client : nil })
            XamlApplication.keyDown = { WebPageKeys.take($0) }
            WindowsAgentToolService.shared.attach(to: model)
            WindowsProblemReport.runtimeSelections = model.runtimeSelections
            AppBrowser.shared.notifications = model.systemNotificationCenter
            let remote = RemoteControlService.live(model: model)
            model.remoteControl = remote
            Task { await remote.start() }
            let directory = RemoteHostDirectory.live()
            model.followRemoteHosts(directory)
            model.launchAtLogin = .live()
            if let updater {
                model.settingsUpdateChecks = YardletSettingSwitch(get: { [weak updater] in updater?.checksAutomatically == true },
                                                                  set: { [weak updater] in updater?.checksAutomatically = $0 })
            }
            let window = MainWindow(model: model, directory: directory, updater: updater)
            window.open()
            let executable = Bundle.main.executableURL
            QAEventLog.shared.write(WindowsLinkProtocol.register(
                executable: executable, replacing: WindowsUpdater.feed(besides: executable) != nil))
            let links = WindowsLinkReceiver(open: { [weak model] in model?.bringForwardFromMenuBar() },
                                            receive: { [weak window] link in window?.receive(link) })
            if let link = WindowsLinkProtocol.link(in: CommandLine.arguments) { window.receive(link) }
            directory.startAutoConnect()
            let handle = HWND(bitPattern: UInt(window.windowHandle))
            attention.mainWindow = handle
            attention.onBringForward = { [weak window] in window?.cameForward() }
            let quit = AppQuit(model: model, updater: updater, owner: { [weak window] in window?.dialogOwner })
            let tray = WindowsTrayIcon.live(model: model, update: { [weak updater] in updater?.line },
                                            installUpdate: { [weak quit] in quit?.offerUpdate() },
                                            quit: { [weak quit] in quit?.start() })
            window.onOfferUpdate = { [weak quit] in quit?.offerUpdate() }
            window.onRestart = { [weak quit] in quit?.restart() }
            quit.onLeave = { [weak window, weak tray, weak links] in
                links?.remove()
                window?.hideForQuit()
                tray?.remove()
            }
            quit.onEnd = { [weak window] in
                window?.close()
                PostQuitMessage(0)
            }
            tray.update()
            window.onTrayPreferenceChange = { [weak tray] in tray?.update() }
            QAEventLog.shared.write(console)
            QAEventLog.shared.write("language: \(L10n.windowsLanguageNote)")
            QAHarnessCheck.runIfAsked(model: model)
            QABrowserCheck.runIfAsked()
            updater?.start()
            let activeCounter = ActiveCounter.release(version: updater?.currentVersion, isRelease: updater != nil)
            activeCounter?.start()
            let workActivity = WindowsWorkActivity()
            workActivity.follow(model)
            let closeToTray = handle.map { handle in
                WindowsCloseToTray(
                    window: handle,
                    keepsRunning: { [weak tray, weak quit] in tray?.isShown == true && quit?.isLeaving != true },
                    mayClose: { [weak quit] in quit?.mayClose() ?? true },
                    onHide: { [weak window] in window?.hiddenToTray() },
                    onSeen: { [weak window] in window?.setSeen($0) },
                    onSessionEnd: { [weak window, weak tray, weak updater] in
                        window?.saveBeforeQuit()
                        tray?.remove()
                        updater?.applyOnExit()
                    },
                    onSleep: { asleep in
                        if asleep { directory.pauseAutoConnect() } else { directory.wakeAutoConnect() }
                    },
                    onPowerChange: { [weak workActivity] in workActivity?.refresh() })
            }
            return (window, updater, tray, closeToTray, links, activeCounter, workActivity, quit)
        }
        mainWindow = window
        self.updater = updater
        self.tray = tray
        self.closeToTray = closeToTray
        self.links = links
        self.activeCounter = activeCounter
        self.workActivity = workActivity
        self.quit = quit
    }
}
