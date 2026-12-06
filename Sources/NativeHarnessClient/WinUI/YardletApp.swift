import Foundation
import WinSDK
import WinUI
import WinUIApplication

@main
final class YardletApp: XamlApplication {
    private var mainWindow: MainWindow?
    private var updater: WindowsUpdater?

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
        let updater = updater
        MainActor.assumeIsolated { updater?.applyOnExit() }
        self.updater = nil
        mainWindow = nil
    }

    override func launched() {
        let console = WindowsConsole.makeHidden()
        let (window, updater) = MainActor.assumeIsolated {
            let attention = WindowsApplicationAttention()
            let model = AppModel.live(applicationAttention: attention)
            let remote = RemoteControlService.live(model: model)
            model.remoteControl = remote
            Task { await remote.start() }
            let window = MainWindow(model: model, directory: RemoteHostDirectory.live())
            window.open()
            attention.mainWindow = HWND(bitPattern: UInt(window.windowHandle))
            attention.onBringForward = { [weak window] in
                let shown = window
                Task { @MainActor in shown?.showSelectedTask() }
            }
            QAEventLog.shared.write(console)
            QAEventLog.shared.write("language: \(L10n.windowsLanguageNote)")
            QAHarnessCheck.runIfAsked(model: model)
            let updater = WindowsUpdater.installed { QAEventLog.shared.write($0) }
            updater?.start()
            return (window, updater)
        }
        mainWindow = window
        self.updater = updater
    }
}
