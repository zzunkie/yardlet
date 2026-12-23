import Foundation
import WinSDK

enum WindowsClipboard {
    enum Attachment: Equatable {
        case files([URL])
        case png(Data)
        case bitmap(Data)

        var png: (@Sendable () -> Data?)? {
            switch self {
            case .files: nil
            case let .png(data): { data }
            case let .bitmap(data): { DeviceIndependentBitmap.png(from: data) }
            }
        }
    }

    @MainActor
    static func attachment(window: UInt64) -> Attachment? {
        guard OpenClipboard(HWND(bitPattern: UInt(window))) else { return nil }
        defer { CloseClipboard() }
        if IsClipboardFormatAvailable(UINT(CF_HDROP)), let handle = GetClipboardData(UINT(CF_HDROP)) {
            let drop = HDROP(OpaquePointer(handle))
            let count = DragQueryFileW(drop, 0xFFFF_FFFF, nil, 0)
            var urls: [URL] = []
            for index in 0..<count {
                let length = DragQueryFileW(drop, index, nil, 0)
                var buffer = [WCHAR](repeating: 0, count: Int(length) + 1)
                guard DragQueryFileW(drop, index, &buffer, length + 1) > 0 else { continue }
                urls.append(URL(filePath: String(decodingCString: buffer, as: UTF16.self)))
            }
            if !urls.isEmpty { return .files(urls) }
        }
        if IsClipboardFormatAvailable(UINT(CF_UNICODETEXT)) { return nil }
        let pngFormat = "PNG".withCString(encodedAs: UTF16.self) { RegisterClipboardFormatW($0) }
        if pngFormat != 0, IsClipboardFormatAvailable(pngFormat), let png = bytes(of: GetClipboardData(pngFormat)) {
            return .png(png)
        }
        if IsClipboardFormatAvailable(UINT(CF_DIB)), let dib = bytes(of: GetClipboardData(UINT(CF_DIB))) {
            return .bitmap(dib)
        }
        return nil
    }

    @MainActor
    static func text(window: UInt64) -> String? {
        guard OpenClipboard(HWND(bitPattern: UInt(window))) else { return nil }
        defer { CloseClipboard() }
        guard let handle = GetClipboardData(UINT(CF_UNICODETEXT)), let locked = GlobalLock(handle) else { return nil }
        defer { GlobalUnlock(handle) }
        let units = UnsafeBufferPointer(start: locked.assumingMemoryBound(to: WCHAR.self),
                                        count: Int(GlobalSize(handle)) / MemoryLayout<WCHAR>.size)
        return String(decoding: units.prefix { $0 != 0 }, as: UTF16.self)
    }

    private static func bytes(of handle: HANDLE?) -> Data? {
        guard let handle, let locked = GlobalLock(handle) else { return nil }
        defer { GlobalUnlock(handle) }
        let size = GlobalSize(handle)
        guard size > 0 else { return nil }
        return Data(bytes: locked, count: Int(size))
    }
}
