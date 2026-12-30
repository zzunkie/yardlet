import Foundation
import WinSDK

enum WindowsSessionState {
    private static let currentSession = DWORD.max
    private static let sessionInfoEx: Int32 = 25
    private static let level: DWORD = 1
    private static let flagsOffset = 16
    private static let locked: Int32 = 0

    static func isLocked() -> Bool {
        typealias Query = @convention(c) (HANDLE?, DWORD, Int32, UnsafeMutablePointer<UnsafeMutableRawPointer?>?,
                                          UnsafeMutablePointer<DWORD>?) -> WindowsBool
        typealias Free = @convention(c) (UnsafeMutableRawPointer?) -> Void
        guard let library = "wtsapi32.dll".withCString(encodedAs: UTF16.self, { LoadLibraryW($0) }),
              let query = GetProcAddress(library, "WTSQuerySessionInformationW"),
              let free = GetProcAddress(library, "WTSFreeMemory") else { return false }
        var answer: UnsafeMutableRawPointer?
        var size: DWORD = 0
        guard unsafeBitCast(query, to: Query.self)(nil, currentSession, sessionInfoEx, &answer, &size).boolValue,
              let answer else { return false }
        defer { unsafeBitCast(free, to: Free.self)(answer) }
        return isLocked(UnsafeRawBufferPointer(start: answer, count: Int(size)))
    }

    static func isLocked(_ answer: UnsafeRawBufferPointer) -> Bool {
        answer.count >= flagsOffset + MemoryLayout<Int32>.size
            && answer.loadUnaligned(as: DWORD.self) == level
            && answer.loadUnaligned(fromByteOffset: flagsOffset, as: Int32.self) == locked
    }
}
