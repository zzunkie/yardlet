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

    required init() {
        super.init()
    }

    override class func willStart() {
        let timeZone = WindowsTimeZone.adopt()
        VelopackStart.run()
        MainActor.assumeIsolated { QAEventLog.shared.write(timeZone) }
        let note = WindowsAppRuntimeDeployment.ensure(within: 180)
        MainActor.assumeIsolated { QAEventLog.shared.write(note) }
    }

    override func shutDown(exitCode: Int32) {
        let (updater, tray) = (updater, tray)
        MainActor.assumeIsolated {
            tray?.remove()
            updater?.applyOnExit()
        }
        self.updater = nil
        self.tray = nil
        closeToTray = nil
        mainWindow = nil
    }

    override func launched() {
        let console = WindowsConsole.makeHidden()
        let (window, updater, tray, closeToTray) = MainActor.assumeIsolated {
            let attention = WindowsApplicationAttention()
            let model = AppModel.live(applicationAttention: attention)
            let remote = RemoteControlService.live(model: model)
            model.remoteControl = remote
            Task { await remote.start() }
            let directory = RemoteHostDirectory.live()
            let window = MainWindow(model: model, directory: directory)
            window.open()
            directory.startAutoConnect()
            let handle = HWND(bitPattern: UInt(window.windowHandle))
            attention.mainWindow = handle
            attention.onBringForward = { [weak window] in window?.cameForward() }
            let tray = WindowsTrayIcon.live(model: model) { [weak window] in
                window?.close()
                PostQuitMessage(0)
            }
            tray.update()
            window.onTrayPreferenceChange = { [weak tray] in tray?.update() }
            QAEventLog.shared.write(console)
            QAEventLog.shared.write("language: \(L10n.windowsLanguageNote)")
            QAHarnessCheck.runIfAsked(model: model)
            let updater = WindowsUpdater.installed { QAEventLog.shared.write($0) }
            updater?.start()
            let closeToTray = handle.map { handle in
                WindowsCloseToTray(
                    window: handle,
                    keepsRunning: { [weak tray] in tray.map { $0.isShown && !$0.isQuitting } ?? false },
                    onHide: { [weak window] in window?.hiddenToTray() },
                    onSessionEnd: { [weak window, weak tray, weak updater] in
                        window?.saveWindowState()
                        tray?.remove()
                        updater?.applyOnExit()
                    },
                    onSleep: { asleep in
                        if asleep { directory.pauseAutoConnect() } else { directory.wakeAutoConnect() }
                    })
            }
            return (window, updater, tray, closeToTray)
        }
        mainWindow = window
        self.updater = updater
        self.tray = tray
        self.closeToTray = closeToTray
    }
}
