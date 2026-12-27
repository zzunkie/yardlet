import Crypto
import Foundation
@_spi(WinRTInternal) import WinAppSDK
@_spi(WinRTInternal) @preconcurrency import WindowsFoundation
import WinSDK
import WinUIApplication
import YardletRemote

@MainActor
final class LocalSystemNotificationCenter: SystemNotificationCenter {
    private var registration: Bool?
    private var isRegistered: Bool { registration == true }
    private var responseHandler: (@MainActor (SystemNotificationResponse) -> Void)?

    func authorization() async -> SystemNotificationAuthorization {
        guard register() else { return .unknown }
        switch setting {
        case .enabled: return .authorized
        case .disabledForApplication, .disabledForUser, .disabledByGroupPolicy, .disabledByManifest: return .denied
        default: return .unknown
        }
    }

    private var setting: AppNotificationSetting? {
        let manager: __ABI_Microsoft_Windows_AppNotifications.IAppNotificationManager? =
            AppNotificationManager.default?.getInterfaceForCaching()
        return try? manager?.get_Setting()
    }

    func requestAuthorization() async -> Bool {
        await authorization().isDeliverable
    }

    func allowsBadges() async -> Bool { true }

    func post(title: String, body: String, identifier: String) async {
        show(title: title, body: body, identifier: identifier, launch: nil, allowOnce: nil, whileActive: false)
    }

    func post(_ notification: SystemNotification) async {
        let open = SystemNotificationResponse(target: notification.target, action: .open)
        let allowOnce = notification.offersAllowOnce
            ? SystemNotificationResponse(target: notification.target, action: .allowOnce) : nil
        show(title: notification.title, body: notification.body, identifier: notification.identifier,
             launch: open.argument, allowOnce: allowOnce?.argument, whileActive: notification.showsWhileActive)
    }

    func removeNotifications(identifiers: [String]) {
        guard isRegistered, !identifiers.isEmpty else { return }
        let tags = identifiers.map(Self.tag)
        Task {
            for tag in tags { _ = try? await AppNotificationManager.default.removeByTagAsync(tag)?.get() }
        }
    }

    func setResponseHandler(_ handler: @escaping @MainActor (SystemNotificationResponse) -> Void) {
        responseHandler = handler
        register()
    }

    @discardableResult
    private func register() -> Bool {
        if let registration { return registration }
        registration = false
        guard (try? AppNotificationManager.isSupported()) == true, let manager = AppNotificationManager.default else {
            QAEventLog.shared.write("notifications: not supported")
            return false
        }
        _ = manager.notificationInvoked.addHandler { @Sendable [weak self] _, args in
            let argument = args?.argument ?? ""
            let center = self
            Task { @MainActor in center?.invoked(argument) }
        }
        do {
            if let icon = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("Yardlet.ico"),
               FileManager.default.fileExists(atPath: icon.nativePath) {
                try manager.register("Yardlet", Uri(icon.nativePath))
            } else {
                try manager.register()
            }
        } catch {
            QAEventLog.shared.write("notifications: not registered: \(QAEventLog.masked(error))")
            return false
        }
        registration = true
        QAEventLog.shared.write("notifications: registered")
        if WindowsNotificationLaunch.isClick(CommandLine.arguments) { readFirstClick() }
        return true
    }

    private func readFirstClick() {
        Task { [weak self] in
            guard let argument = await WindowsNotificationLaunch.argument() else {
                return QAEventLog.shared.write("start: for a notification, no click came")
            }
            QAEventLog.shared.write("start: by a click on a notification")
            self?.invoked(argument)
        }
    }

    private func invoked(_ argument: String) {
        guard let response = SystemNotificationResponse(argument: argument) else {
            QAEventLog.shared.write("notification clicked: open Yardlet")
            return WindowsAgentToolService.shared.bringsForward()
        }
        QAEventLog.shared.write("notification clicked: \(response.action == .allowOnce ? "allow once" : "open")")
        responseHandler?(response)
    }

    private func show(title: String, body: String, identifier: String, launch: String?, allowOnce: String?,
                      whileActive: Bool) {
        guard register(), setting == .enabled else { return }
        guard whileActive || !WindowsForeground.isYardlet else {
            QAEventLog.shared.write("notification held: Yardlet is in front")
            return
        }
        guard !QABackground.isOn else { return QAEventLog.shared.write("notification held for a check: \(title)") }
        let payload = Self.payload(title: title, body: body, launch: launch, allowOnce: allowOnce,
                                   sound: NotificationSound.current())
        do {
            let notification = try Self.notification(payload)
            notification.tag = Self.tag(identifier)
            try AppNotificationManager.default.show(notification)
            QAEventLog.shared.write("notification shown: \(QAEventLog.masked(title))")
        } catch {
            QAEventLog.shared.write("notification not shown: \(QAEventLog.masked(error))")
        }
    }

    private static func notification(_ payload: String) throws -> AppNotification {
        let made: __ABI_Microsoft_Windows_AppNotifications.IAppNotificationFactory =
            try RoGetActivationFactory("Microsoft.Windows.AppNotifications.AppNotification")
        return AppNotification(fromAbi: try made.CreateInstance(payload))
    }

    static func payload(title: String, body: String, launch: String?, allowOnce: String?, sound: String) -> String {
        var xml = "<toast" + (launch.map { " launch=\"\(escaped($0))\"" } ?? "") + ">"
        xml += "<visual><binding template=\"ToastGeneric\"><text>\(escaped(title))</text><text>\(escaped(body))</text>"
        xml += "</binding></visual>"
        if let allowOnce {
            xml += "<actions><action content=\"\(escaped(L10n.string("Allow once")))\" arguments=\"\(escaped(allowOnce))\"/>"
            xml += "</actions>"
        }
        return xml + WindowsNotificationSound.toastAudio(sound) + "</toast>"
    }

    private static func escaped(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter(isAllowed)))
            .replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    private static func isAllowed(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x9, 0xA, 0xD: true
        case 0..<0x20, 0xFFFE, 0xFFFF: false
        default: true
        }
    }

    private static func tag(_ identifier: String) -> String {
        SHA256.hash(data: Data(identifier.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

enum WindowsNotificationRegistration {
    static func remove(appUserModelID: String, within seconds: Int) -> String {
        guard isRegistered(appUserModelID) else { return "notifications: none registered" }
        let outcome = Outcome()
        let finished = DispatchSemaphore(value: 0)
        let worker = Thread {
            _ = RoInitialize(RO_INIT_MULTITHREADED)
            outcome.set(unregister(appUserModelID, within: seconds))
            RoUninitialize()
            finished.signal()
        }
        worker.start()
        guard finished.wait(timeout: .now() + .seconds(seconds)) == .success else {
            return "notifications: still removing after \(seconds) s"
        }
        return outcome.words
    }

    private static func isRegistered(_ appUserModelID: String) -> Bool {
        var key: HKEY?
        let opened = ("Software\\Classes\\AppUserModelId\\" + appUserModelID).withCString(encodedAs: UTF16.self) {
            RegOpenKeyExW(HKEY_CURRENT_USER, $0, 0, REGSAM(KEY_QUERY_VALUE), &key)
        }
        guard opened == ERROR_SUCCESS else { return false }
        RegCloseKey(key)
        return true
    }

    private static func unregister(_ appUserModelID: String, within seconds: Int) -> String {
        do {
            try XamlApplication.startWindowsAppRuntimeWithoutWindow()
        } catch {
            return "notifications: not removed: \(QAEventLog.masked(error))"
        }
        let named = appUserModelID.withCString(encodedAs: UTF16.self) { SetCurrentProcessExplicitAppUserModelID($0) }
        guard named >= 0 else { return "notifications: not removed: SetCurrentProcessExplicitAppUserModelID \(named)" }
        guard (try? AppNotificationManager.isSupported()) == true, let manager = AppNotificationManager.default else {
            return "notifications: not supported"
        }
        var words: [String] = []
        do {
            if let removal = try manager.removeAllAsync() {
                let deadline = SteadyTime.now.addingTimeInterval(Double(seconds) / 2)
                while removal.status == .started, SteadyTime.now < deadline { Sleep(50) }
                try removal.getResults()
            }
            words.append("removed the notifications")
        } catch {
            words.append("notifications not removed: \(QAEventLog.masked(error))")
        }
        do {
            try manager.unregisterAll()
            words.append("unregistered")
        } catch {
            words.append("not unregistered: \(QAEventLog.masked(error))")
        }
        return "notifications: " + words.joined(separator: ", ")
    }

    private final class Outcome: @unchecked Sendable {
        private let lock = NSLock()
        private var stored = ""

        var words: String { lock.withLock { stored } }

        func set(_ words: String) {
            lock.withLock { stored = words }
        }
    }
}

enum WindowsForeground {
    static var isYardlet: Bool {
        guard let window = GetForegroundWindow() else { return false }
        var process: DWORD = 0
        _ = GetWindowThreadProcessId(window, &process)
        return process == GetCurrentProcessId()
    }

    @MainActor
    static func bring(_ handle: UInt64) {
        guard let window = HWND(bitPattern: UInt(handle)), IsWindow(window),
              !QABackground.holds("bringing a window to the front") else { return }
        if IsIconic(window) { _ = ShowWindow(window, SW_RESTORE) }
        returnToScreen(window)
        _ = SetForegroundWindow(window)
    }

    static func returnToScreen(_ window: HWND) {
        guard MonitorFromWindow(window, DWORD(MONITOR_DEFAULTTONULL)) == nil else { return }
        var placement = WINDOWPLACEMENT()
        placement.length = UINT(MemoryLayout<WINDOWPLACEMENT>.size)
        guard GetWindowPlacement(window, &placement) else { return }
        _ = SetWindowPlacement(window, &placement)
        Task { @MainActor in QAEventLog.shared.write("window: back on a screen") }
    }
}
