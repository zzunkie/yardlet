import Foundation
import WinSDK
import WinUI
import WinUIApplication

@main
final class YardletApp: XamlApplication {
    private var mainWindows: MainWindows?
    private var updater: WindowsUpdater?
    private var tray: WindowsTrayIcon?
    private var links: WindowsLinkReceiver?
    private var activeCounter: ActiveCounter?
    private var workActivity: WindowsWorkActivity?
    private var quit: AppQuit?
    private var hangWatch: WindowsHangWatch?

    required init() {
        super.init()
    }

    override class func willStart() {
        WindowsErrorBoxes.leaveOut()
        WindowsRelaunch.leaveStartFolder()
        _ = WindowsComponents.stayLoaded
        let displayScale = WindowsDisplayScale.followScreens()
        let timeZone = WindowsTimeZone.adopt()
        let left = HostSessionEnvironment.detachFromHostSession(keeping: QABackground.isOn ? ["CLAUDE_CONFIG_DIR"] : [])
        if VelopackStart.isHook(CommandLine.arguments) { VelopackStart.run(appliesWaitingUpdate: false) }
        let start = WindowsSingleCopy.startAsking(link: WindowsLinkProtocol.link(in: CommandLine.arguments), click: {
            WindowsNotificationLaunch.isClick(CommandLine.arguments) ? WindowsNotificationLaunch.argumentForAnotherCopy() : nil
        })
        if !start.opens {
            if let note = start.note { QAEventLog.append(note) }
            if start == .administratorsCopy { WindowsSingleCopy.tellOfAdministratorsCopy() }
            ExitProcess(0)
        }
        let waiting = VelopackStart.run(appliesWaitingUpdate: start == .only)
        MainActor.assumeIsolated {
            QAEventLog.shared.write(timeZone)
            QAEventLog.shared.write(displayScale)
            if left > 0 { QAEventLog.shared.write("start: left \(left) variables of an outer session") }
            if let note = start.note { QAEventLog.shared.write(note) }
            if let waiting { QAEventLog.shared.write(waiting) }
        }
        let note = WindowsAppRuntimeDeployment.ensure(within: WindowsAppRuntimeDeployment.startLimit, showsWait: true)
        MainActor.assumeIsolated { QAEventLog.shared.write(note) }
    }

    override func shutDown(exitCode: Int32) {
        hangWatch?.stop()
        let (updater, tray, links) = (updater, tray, links)
        let leavesRestart = MainActor.assumeIsolated {
            links?.remove()
            tray?.remove()
            updater?.applyOnExit()
            return updater?.leavesRestart == true
        }
        self.links = nil
        let activeCounter = activeCounter
        MainActor.assumeIsolated { activeCounter?.stop() }
        self.activeCounter = nil
        MainActor.assumeIsolated {
            WindowsAgentToolService.shared.shutDown()
            MermaidDiagrams.shared.stop()
            MermaidDiagrams.drawings.stop()
            AppBrowser.shared.shutDown()
        }
        self.updater = nil
        workActivity = nil
        let quit = quit
        MainActor.assumeIsolated {
            if leavesRestart || quit?.reopens == true { QAEventLog.shared.write("quit: opening again: \(WindowsRelaunch.open())") }
        }
        self.quit = nil
        self.tray = nil
        mainWindows = nil
    }

    override func launched() {
        let console = WindowsConsole.makeHidden()
        let (windows, updater, tray, links, activeCounter, workActivity, quit) = MainActor.assumeIsolated {
            InterfaceFonts.shared.use(ColorTheme.current().font)
            AttachmentCheck.redrawsPictures(with: WindowsAttachmentPictures.redraw)
            let updater = WindowsUpdater.installed { QAEventLog.shared.write($0) }
            PrivateFeedbackContext.installedVersion = updater?.currentVersion
            let attention = WindowsApplicationAttention()
            let model = AppModel.live(applicationAttention: attention,
                                      browserClient: { AppBrowser.shared.client })
            XamlApplication.keyDown = { WindowKeyboard.saw($0) && (HeldKeys.ignores($0) || WebPageKeys.take($0)) }
            WindowsAgentToolService.shared.attach(to: model)
            WindowsProblemReport.runtimeSelections = model.runtimeSelections
            AppBrowser.shared.notifications = model.systemNotificationCenter
            WindowsDeskPresence.install()
            let remote = RemoteControlService.live(model: model)
            model.remoteControl = remote
            model.watchShownTasksForPresence()
            let directory = RemoteHostDirectory.live()
            model.followRemoteHosts(directory)
            model.launchAtLogin = .live()
            if let updater {
                model.settingsUpdateChecks = YardletSettingSwitch(get: { [weak updater] in updater?.checksAutomatically == true },
                                                                  set: { [weak updater] in updater?.checksAutomatically = $0 })
            }
            let windows = MainWindows(model: model, directory: directory, updater: updater)
            model.taskWorkspaces.panelWouldCoverTyping = { [weak windows] task in
                windows?.all.contains { !$0.isEnded && $0.wouldCoverTyping(in: task) } ?? false
            }
            windows.onRestored = { Task { await remote.start() } }
            windows.start()
            WindowsAppRuntimeDeployment.closeWaitWindow()
            let executable = Bundle.main.executableURL
            if !QABackground.holds("the registration of links") {
                QAEventLog.shared.write(WindowsLinkProtocol.register(
                    executable: executable, replacing: executable.map(WindowsBrowserRegistration.isInstalled) == true))
            }
            QAEventLog.shared.write(WindowsBrowserRegistration.register(executable: executable))
            let links = WindowsLinkReceiver(open: { [weak model] in model?.bringForwardFromMenuBar() },
                                            receive: { [weak windows] link in windows?.receive(link) },
                                            clicked: { [weak model] click in
                                                Task { await model?.handleNotificationResponse(click) }
                                            })
            if let link = WindowsLinkProtocol.link(in: CommandLine.arguments) { windows.receive(link) }
            directory.startAutoConnect()
            directory.followNetwork(RemoteHostPlatform.current.watchNetwork)
            attention.front = { [weak windows] in windows?.front?.windowHandle }
            attention.windows = { [weak windows] in windows?.windowHandles ?? [] }
            attention.onBringForward = { [weak windows] in windows?.front?.cameForward() }
            WindowsHelloQuestion.mainWindow = { [weak windows] in windows?.front?.windowHandle }
            let quit = AppQuit(model: model, updater: updater, owner: { [weak windows] in windows?.front?.dialogOwner })
            let tray = WindowsTrayIcon.live(model: model, update: { [weak updater] in updater?.line },
                                            installUpdate: { [weak quit] in quit?.offerUpdate() },
                                            quit: { [weak quit] in quit?.start() })
            quit.bringForward = { [weak windows] in windows?.bringForward($0) }
            quit.isSigningIn = { [weak windows, weak model] in
                windows?.signIn.holdsRestart == true || RemoteConnectorSetupClient.underWay > 0
                    || model?.connectorCenter?.activity.values.contains(.waitingForBrowser) == true
            }
            quit.unsavedNotes = { [weak windows] in NewDesign.shows(.notes) ? windows?.unsavedNotes() ?? [] : [] }
            windows.onOfferUpdate = { [weak quit] in quit?.offerUpdate() }
            windows.onRestart = { [weak quit] in quit?.restart() }
            quit.onLeave = { [weak windows, weak tray, weak links] in
                links?.remove()
                windows?.hideForQuit()
                tray?.remove()
            }
            quit.onEnd = { [weak windows] in
                windows?.close()
                PostQuitMessage(0)
            }
            tray.isOnlyWayBack = { [weak windows] in windows?.all.allSatisfy(\.isInTray) == true }
            tray.update()
            QAEventLog.shared.write(console)
            QAEventLog.shared.write("language: \(L10n.windowsLanguageNote)")
            QAHarnessCheck.runIfAsked(model: model)
            QABrowserCheck.runIfAsked()
            updater?.start()
            let activeCounter = ActiveCounter.release(version: updater?.currentVersion, isRelease: updater != nil)
            activeCounter?.start()
            let workActivity = WindowsWorkActivity()
            workActivity.follow(model)
            windows.onOpen = { [weak windows, weak tray, weak quit, weak updater, weak workActivity] window in
                guard let handle = HWND(bitPattern: UInt(window.windowHandle)) else { return }
                _ = WindowsCloseToTray(
                    window: handle,
                    answer: { [weak windows, weak window, weak tray, weak quit] in
                        guard let windows, let window else { return .close }
                        return windows.answer(closing: window, quit: quit, tray: tray)
                    },
                    onHide: { [weak window, weak model] in
                        window?.hiddenToTray()
                        guard let center = model?.systemNotificationCenter else { return }
                        Task { await HiddenWindowNotice.tellOnce(through: center) { window?.isInTray == true } }
                    },
                    onSeen: { [weak window, weak tray] in
                        window?.setSeen($0)
                        tray?.update()
                    },
                    onSessionEnd: { [weak model, weak windows, weak tray] in
                        windows?.saveBeforeQuit(endsSession: true)
                        model?.interruptAgentRunsForQuit()
                        model?.finishSavesBeforeQuit()
                        AppBrowser.shared.saveAddresses()
                        tray?.remove()
                    },
                    onSleep: { [weak model] asleep in
                        if asleep {
                            model?.scheduledTasks.computerSleeps()
                            return directory.pauseAutoConnect()
                        }
                        directory.wakeAutoConnect()
                        model?.scheduledTasks.computerWoke()
                        model?.remoteControl?.computerWoke()
                    },
                    onLock: { WindowsAgentToolService.shared.vault?.lock() },
                    onPowerChange: { [weak workActivity, weak model] in
                        workActivity?.refresh()
                        model?.remoteControl?.refreshAwake()
                    },
                    onColorsChange: { WindowsTheme.readContrastSoon() },
                    onTaskbarButton: { [weak attention] in attention?.taskbarButtonCreated() },
                    onScaleChange: { [weak attention] in attention?.scaleChanged() })
                WindowsHeldTitleBar.follow(window.windowHandle)
                if !IsWindowVisible(handle) { window.goneToTray() }
            }
            for window in windows.all { windows.onOpen(window) }
            windows.onChange = { [weak attention] in attention?.windowsChanged() }
            windows.onHostTaskbar = { [weak attention] in attention?.taskbarButtonCreated() }
            attention.windowsChanged()
            return (windows, updater, tray, links, activeCounter, workActivity, quit)
        }
        mainWindows = windows
        self.updater = updater
        self.tray = tray
        self.links = links
        self.activeCounter = activeCounter
        self.workActivity = workActivity
        self.quit = quit
        hangWatch = MainActor.assumeIsolated { Self.watchForHangs() }
    }

    @MainActor
    private static func watchForHangs() -> WindowsHangWatch? {
        guard let folder = WindowsProblemReport.logFolder else { return nil }
        let watch = WindowsHangWatch.logging(to: folder.appending(path: "hangs.log"), app: PrivateFeedbackContext.currentApp)
        guard watch.start() else { return nil }
        XamlApplication.turned = { watch.turned(busy: $0) }
        return watch
    }
}
