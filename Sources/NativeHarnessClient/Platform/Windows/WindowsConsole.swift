import Foundation
import WinSDK

enum WindowsConsole {
    private struct Options {
        var mode: Int32 = 2
        var useShowWindow: Int32 = 0
        var showWindow: UInt16 = 0
    }

    private typealias AllocConsoleWithOptions = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutablePointer<Int32>?) -> HRESULT

    @discardableResult
    static func makeHidden() -> String {
        guard GetConsoleWindow() == nil else { return "console: had one" }
        guard let kernel = "kernel32.dll".withCString(encodedAs: UTF16.self, { GetModuleHandleW($0) }),
              let address = GetProcAddress(kernel, "AllocConsoleWithOptions") else { return "console: no AllocConsoleWithOptions" }
        let handles = [-10, -11, -12].map { DWORD(bitPattern: $0) }.map { ($0, GetStdHandle($0)) }
        let allocate = unsafeBitCast(address, to: AllocConsoleWithOptions.self)
        var options = Options()
        var result: Int32 = 0
        let status = withUnsafeMutablePointer(to: &options) { allocate(UnsafeMutableRawPointer($0), &result) }
        for (kind, handle) in handles where handle != nil && handle != INVALID_HANDLE_VALUE {
            SetStdHandle(kind, handle)
        }
        return "console: status \(String(UInt32(bitPattern: status), radix: 16)), result \(result), window \(GetConsoleWindow() != nil)"
    }
}
