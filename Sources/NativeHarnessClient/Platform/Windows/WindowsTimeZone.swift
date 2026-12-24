import Foundation
import Synchronization
import WinSDK

enum WindowsTimeZone {
    private static let adopted = Mutex<String?>(nil)

    static func adopt() -> String {
        if let set = ProcessInfo.processInfo.environment["TZ"] { return "time zone: \(TimeZone.current.identifier) (TZ \(set))" }
        guard let identifier = systemIdentifier() else { return "time zone: \(TimeZone.current.identifier) (no system ICU)" }
        return "time zone: \(use(identifier))"
    }

    static func adoptIfChanged() -> String? {
        guard let known = adopted.withLock({ $0 }), let identifier = systemIdentifier(), identifier != known else { return nil }
        return "time zone: now \(use(identifier))"
    }

    @discardableResult
    static func use(_ identifier: String) -> String {
        setTZ(identifier)
        NSTimeZone.resetSystemTimeZone()
        let found = TimeZone.current.identifier
        setTZ(nil)
        adopted.withLock { $0 = identifier }
        NotificationCenter.default.post(name: .NSSystemTimeZoneDidChange, object: nil)
        return found
    }

    private static func setTZ(_ value: String?) {
        "TZ".withCString(encodedAs: UTF16.self) { name in
            if let value {
                _ = value.withCString(encodedAs: UTF16.self) { SetEnvironmentVariableW(name, $0) }
            } else {
                _ = SetEnvironmentVariableW(name, nil)
            }
        }
    }

    private typealias DefaultTimeZone = @convention(c) (UnsafeMutablePointer<UInt16>?, Int32, UnsafeMutablePointer<Int32>?) -> Int32

    private static func systemIdentifier() -> String? {
        let places = DWORD(LOAD_LIBRARY_SEARCH_SYSTEM32)
        guard let module = "icu.dll".withCString(encodedAs: UTF16.self, { LoadLibraryExW($0, nil, places) }),
              let address = GetProcAddress(module, "ucal_getHostTimeZone") ?? GetProcAddress(module, "ucal_getDefaultTimeZone")
        else { return nil }
        let defaultTimeZone = unsafeBitCast(address, to: DefaultTimeZone.self)
        var name = [UInt16](repeating: 0, count: 128)
        var status: Int32 = 0
        let length = defaultTimeZone(&name, Int32(name.count), &status)
        guard status <= 0, length > 0, Int(length) <= name.count else { return nil }
        let identifier = String(decoding: name.prefix(Int(length)), as: UTF16.self)
        return TimeZone(identifier: identifier) == nil ? nil : identifier
    }
}
