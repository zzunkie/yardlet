import Foundation
import WinSDK

enum WindowsRunningPrograms {
    static func contains(_ program: URL) -> Bool {
        let file = ExecutableLookup.current.nativePath(program).withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_WRITE), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil,
                        DWORD(OPEN_EXISTING), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        }
        guard let file, file != INVALID_HANDLE_VALUE else { return GetLastError() == DWORD(ERROR_SHARING_VIOLATION) }
        CloseHandle(file)
        return false
    }
}
