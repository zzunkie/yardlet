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
            let window = MainWindow(model: model, directory: RemoteHostDirectory.live())
            window.open()
            let handle = HWND(bitPattern: UInt(window.windowHandle))
            attention.mainWindow = handle
            attention.onBringForward = { [weak window] in
                let shown = window
                Task { @MainActor in shown?.showSelectedTask() }
            }
            let tray = WindowsTrayIcon.live(model: model) { [weak window] in
                window?.close()
                PostQuitMessage(0)
            }
            tray.update()
            window.onTrayPreferenceChange = { tray.update() }
            let closeToTray = handle.map { handle in
                WindowsCloseToTray(window: handle, keepsRunning: { tray.isShown && !tray.isQuitting }) { [weak window] in
                    window?.hiddenToTray()
                }
            }
            QAEventLog.shared.write(console)
            QAEventLog.shared.write("language: \(L10n.windowsLanguageNote)")
            QAHarnessCheck.runIfAsked(model: model)
            let updater = WindowsUpdater.installed { QAEventLog.shared.write($0) }
            updater?.start()
            return (window, updater, tray, closeToTray)
        }
        mainWindow = window
        self.updater = updater
        self.tray = tray
        self.closeToTray = closeToTray
    }
}
