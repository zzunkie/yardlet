import Foundation
import WinSDK
import YardletRemote

enum WindowsLinkProtocol {
    static let scheme = RemoteProtocol.pairingScheme
    private static let classKey = "Software\\Classes\\\(scheme)"
    private static let commandKey = classKey + "\\shell\\open\\command"

    static func link(in arguments: [String]) -> URL? {
        arguments.dropFirst().lazy.compactMap { URL(string: $0) }
            .first { $0.scheme?.lowercased() == scheme }
    }

    static func register(executable: URL?, replacing: Bool) -> String {
        guard let executable else { return "links: no executable" }
        let command = "\"\(executable.nativePath)\" \"%1\""
        let current = read(commandKey)
        if current == command { return "links: registered" }
        if current != nil, !replacing { return "links: kept another registration" }
        guard write(classKey, name: nil, value: "URL:\(YardletProduct.name)"),
              write(classKey, name: "URL Protocol", value: ""),
              write(commandKey, name: nil, value: command) else { return "links: not registered" }
        return "links: registered now"
    }

    static func remove(executableFolder: URL?) -> String {
        guard let current = read(commandKey) else { return "links: none" }
        guard let path = executableFolder?.nativePath, !path.isEmpty else { return "links: left, no folder" }
        let folder = path.hasSuffix("\\") ? path : path + "\\"
        guard current.lowercased().hasPrefix(("\"" + folder).lowercased()) else {
            return "links: left another registration"
        }
        let removed = classKey.withCString(encodedAs: UTF16.self) { RegDeleteTreeW(HKEY_CURRENT_USER, $0) }
        return removed == ERROR_SUCCESS ? "links: removed" : "links: not removed (\(removed))"
    }

    private static func read(_ key: String) -> String? {
        key.withCString(encodedAs: UTF16.self) { key -> String? in
            var size: DWORD = 0
            guard RegGetValueW(HKEY_CURRENT_USER, key, nil, DWORD(RRF_RT_REG_SZ), nil, nil, &size) == ERROR_SUCCESS,
                  size > 0 else { return nil }
            var buffer = [WCHAR](repeating: 0, count: Int(size) / 2 + 1)
            guard RegGetValueW(HKEY_CURRENT_USER, key, nil, DWORD(RRF_RT_REG_SZ), nil, &buffer, &size) == ERROR_SUCCESS
            else { return nil }
            return String(decoding: buffer.prefix { $0 != 0 }, as: UTF16.self)
        }
    }

    private static func write(_ key: String, name: String?, value: String) -> Bool {
        var words = Array(value.utf16) + [0]
        let size = DWORD(words.count * 2)
        let status = key.withCString(encodedAs: UTF16.self) { key -> LSTATUS in
            words.withUnsafeMutableBytes { bytes -> LSTATUS in
                guard let name else {
                    return RegSetKeyValueW(HKEY_CURRENT_USER, key, nil, DWORD(REG_SZ), bytes.baseAddress, size)
                }
                return name.withCString(encodedAs: UTF16.self) { name -> LSTATUS in
                    RegSetKeyValueW(HKEY_CURRENT_USER, key, name, DWORD(REG_SZ), bytes.baseAddress, size)
                }
            }
        }
        return status == ERROR_SUCCESS
    }
}

enum WindowsLinkForwarding {
    static let windowClass = "YardletLinkWindow"
    static let copyDataKind: ULONG_PTR = 0x594C_4E4B
    static let openKind: ULONG_PTR = 0x594C_4F50

    static func isListening(key: String) -> Bool { window(key: key) != nil }

    static func title(key: String) -> String { "\(windowClass) \(key)" }

    private static func window(key: String) -> HWND? {
        windowClass.withCString(encodedAs: UTF16.self) { name in
            title(key: key).withCString(encodedAs: UTF16.self) { FindWindowExW(HWND(bitPattern: -3), nil, name, $0) }
        }
    }

    static func forward(_ link: URL?, key: String) -> Bool {
        guard let target = window(key: key) else { return false }
        var processID: DWORD = 0
        GetWindowThreadProcessId(target, &processID)
        if processID != 0 { _ = AllowSetForegroundWindow(processID) }
        var words = Array((link?.absoluteString ?? YardletProduct.name).utf16)
        let result = words.withUnsafeMutableBytes { bytes -> LRESULT in
            var data = COPYDATASTRUCT()
            data.dwData = link == nil ? openKind : copyDataKind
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
    private var window: HWND?

    init(key: String = WindowsSingleCopy.dataKey, open: @escaping @MainActor () -> Void,
         receive: @escaping @MainActor (URL) -> Void) {
        self.open = open
        self.receive = receive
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
        guard data.dwData == WindowsLinkForwarding.copyDataKind, let bytes = data.lpData, data.cbData > 0,
              data.cbData <= 64 * 1024, data.cbData % 2 == 0 else { return false }
        var words = [UInt16](repeating: 0, count: Int(data.cbData) / 2)
        words.withUnsafeMutableBytes { $0.copyMemory(from: UnsafeRawBufferPointer(start: bytes, count: Int(data.cbData))) }
        guard let link = URL(string: String(decoding: words, as: UTF16.self)),
              link.scheme?.lowercased() == WindowsLinkProtocol.scheme else { return false }
        QAEventLog.shared.write("links: received \(link.host ?? "")")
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
