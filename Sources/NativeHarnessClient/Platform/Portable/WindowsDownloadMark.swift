#if os(Windows)
import Foundation
import WinSDK

enum DownloadMark {
    static func set(on url: URL) {
        let stream = url.nativePath + ":Zone.Identifier"
        let file = stream.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_WRITE), 0, nil, DWORD(CREATE_ALWAYS), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        }
        guard let file, file != INVALID_HANDLE_VALUE else { return }
        defer { CloseHandle(file) }
        Data("[ZoneTransfer]\r\nZoneId=3\r\n".utf8).withUnsafeBytes {
            _ = WriteFile(file, $0.baseAddress, DWORD($0.count), nil, nil)
        }
    }
}
#endif
