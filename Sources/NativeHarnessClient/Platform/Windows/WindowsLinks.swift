import Foundation
import WinSDK
import YardletRemote

enum WindowsLinkProtocol {
    static let scheme = RemoteProtocol.pairingScheme
    static let classKey = "Software\\Classes\\\(scheme)"
    private static let commandPath = "\\shell\\open\\command"

    static func link(in arguments: [String]) -> URL? {
        guard !WindowsOutsideLink.isStart(arguments) else { return WindowsOutsideLink.link(in: arguments) }
        return arguments.dropFirst().lazy.compactMap { URL(string: $0) }
            .first { $0.scheme?.lowercased() == scheme }
    }

    static func register(executable: URL?, replacing: Bool, key classKey: String = classKey,
                         exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.nativePath) }) -> String {
        guard let executable else { return "links: no executable" }
        let command = "\"\(executable.nativePath)\" \"%1\"", commandKey = classKey + commandPath
        let current = WindowsRegistry.text(commandKey)
        if current == command { return "links: registered" }
        if let current, !replacing, !WindowsRegistry.leadsNowhere(current, exists: exists) {
            return "links: kept another registration"
        }
        guard WindowsRegistry.set("URL:\(YardletProduct.name)", of: classKey),
              WindowsRegistry.set("", of: classKey, name: "URL Protocol"),
              WindowsRegistry.set(command, of: commandKey) else { return "links: not registered" }
        return "links: registered now"
    }

    static func remove(executableFolder: URL?, key classKey: String = classKey,
                       exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.nativePath) }) -> String {
        guard let current = WindowsRegistry.text(classKey + commandPath) else { return "links: none" }
        guard WindowsRegistry.runs(current, from: executableFolder) || WindowsRegistry.leadsNowhere(current, exists: exists)
        else { return "links: left another registration" }
        let removed = WindowsRegistry.remove(classKey)
        return removed == ERROR_SUCCESS ? "links: removed" : "links: not removed (\(removed))"
    }
}

enum WindowsLinkForwarding {
    static let windowClass = "YardletLinkWindow"
    static let copyDataKind: ULONG_PTR = 0x594C_4E4B
    static let openKind: ULONG_PTR = 0x594C_4F50
    static let clickKind: ULONG_PTR = 0x594C_434C
    private static let longest = 64 * 1024

    static func isListening(key: String) -> Bool { window(key: key) != nil }

    static func title(key: String) -> String { "\(windowClass) \(key)" }

    private static func window(key: String) -> HWND? {
        windowClass.withCString(encodedAs: UTF16.self) { name in
            title(key: key).withCString(encodedAs: UTF16.self) { FindWindowExW(HWND(bitPattern: -3), nil, name, $0) }
        }
    }

    static func click(_ argument: String) -> SystemNotificationResponse? {
        SystemNotificationResponse(argument: argument).map { SystemNotificationResponse(target: $0.target, action: .open) }
    }

    static func words(of data: COPYDATASTRUCT) -> String? {
        guard let bytes = data.lpData, data.cbData > 0, data.cbData <= longest, data.cbData % 2 == 0 else { return nil }
        var words = [UInt16](repeating: 0, count: Int(data.cbData) / 2)
        words.withUnsafeMutableBytes { $0.copyMemory(from: UnsafeRawBufferPointer(start: bytes, count: Int(data.cbData))) }
        return String(decoding: words, as: UTF16.self)
    }

    static func forward(_ link: URL?, click: String? = nil, key: String) -> Bool {
        guard let target = window(key: key) else { return false }
        var processID: DWORD = 0
        GetWindowThreadProcessId(target, &processID)
        if processID != 0 { _ = AllowSetForegroundWindow(processID) }
        let click = link == nil ? click.flatMap { Self.click($0) == nil ? nil : $0 } : nil
        var words = Array((link?.absoluteString ?? click ?? YardletProduct.name).utf16)
        let result = words.withUnsafeMutableBytes { bytes -> LRESULT in
            var data = COPYDATASTRUCT()
            data.dwData = link != nil ? copyDataKind : click != nil ? clickKind : openKind
            data.cbData = DWORD(bytes.count)
            data.lpData = bytes.baseAddress
            var reply: DWORD_PTR = 0
            let sent = withUnsafeMutablePointer(to: &data) { pointer in
                SendMessageTimeoutW(target, UINT(WM_COPYDATA), 0, LPARAM(Int(bitPattern: pointer)),
                                    UINT(SMTO_ABORTIFHUNG), 5000, &reply)
            }
            return sent == 0 ? 0 : LRESULT(Int(bitPattern: UInt(reply)))
        }
        return result != 0
    }
}

@MainActor
final class WindowsLinkReceiver {
    fileprivate static var current: WindowsLinkReceiver?
    private let open: @MainActor () -> Void
    private let receive: @MainActor (URL) -> Void
    private let clicked: @MainActor (SystemNotificationResponse) -> Void
    private var window: HWND?

    init(key: String = WindowsSingleCopy.dataKey, open: @escaping @MainActor () -> Void,
         receive: @escaping @MainActor (URL) -> Void,
         clicked: @escaping @MainActor (SystemNotificationResponse) -> Void = { _ in }) {
        self.open = open
        self.receive = receive
        self.clicked = clicked
        Self.current = self
        window = Self.makeWindow(title: WindowsLinkForwarding.title(key: key))
        QAEventLog.shared.write(window == nil ? "links: no window" : "links: listening")
    }

    func remove() {
        if let window { DestroyWindow(window) }
        window = nil
        if Self.current === self { Self.current = nil }
    }

    private static func makeWindow(title: String) -> HWND? {
        let instance = GetModuleHandleW(nil)
        return WindowsLinkForwarding.windowClass.withCString(encodedAs: UTF16.self) { name -> HWND? in
            var windowClass = WNDCLASSEXW()
            windowClass.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
            windowClass.lpfnWndProc = linkWindowProcedure
            windowClass.hInstance = instance
            windowClass.lpszClassName = name
            _ = RegisterClassExW(&windowClass)
            return title.withCString(encodedAs: UTF16.self) {
                CreateWindowExW(0, name, $0, 0, 0, 0, 0, 0, HWND(bitPattern: -3), nil, instance, nil)
            }
        }
    }

    fileprivate func handle(_ lParam: LPARAM) -> Bool {
        guard let pointer = UnsafePointer<COPYDATASTRUCT>(bitPattern: Int(lParam)) else { return false }
        let data = pointer.pointee
        if data.dwData == WindowsLinkForwarding.openKind {
            QAEventLog.shared.write("links: opened again")
            Task { @MainActor [weak self] in self?.open() }
            return true
        }
        if data.dwData == WindowsLinkForwarding.clickKind {
            guard let click = WindowsLinkForwarding.words(of: data).flatMap(WindowsLinkForwarding.click) else { return false }
            QAEventLog.shared.write("links: received a click on a notification")
            Task { @MainActor [weak self] in self?.clicked(click) }
            return true
        }
        guard data.dwData == WindowsLinkForwarding.copyDataKind,
              let link = WindowsLinkForwarding.words(of: data).flatMap({ URL(string: $0) }) else { return false }
        let isOutside = WindowsOutsideLink.accepts(link)
        guard isOutside || link.scheme?.lowercased() == WindowsLinkProtocol.scheme else { return false }
        QAEventLog.shared.write("links: received \(isOutside ? "a page" : link.host ?? "")")
        Task { @MainActor [weak self] in self?.receive(link) }
        return true
    }
}

private func linkWindowProcedure(_ window: HWND?, _ message: UINT, _ wParam: WPARAM, _ lParam: LPARAM) -> LRESULT {
    if message == UINT(WM_COPYDATA) {
        let handled = MainActor.assumeIsolated { WindowsLinkReceiver.current?.handle(lParam) ?? false }
        return handled ? 1 : 0
    }
    return DefWindowProcW(window, message, wParam, lParam)
}
