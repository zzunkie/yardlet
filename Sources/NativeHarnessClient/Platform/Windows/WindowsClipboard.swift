import Foundation
import WinSDK

enum WindowsClipboard {
    enum Attachment: Equatable {
        case files([URL])
        case png(Data)
        case bitmap(Data)
        case unsaved([String])

        var isReadable: Bool {
            if case .unsaved = self { false } else { true }
        }

        var png: (@Sendable () -> Data?)? {
            switch self {
            case .files, .unsaved: nil
            case let .png(data): { data }
            case let .bitmap(data): { DeviceIndependentBitmap.png(from: data) }
            }
        }
    }

    @MainActor
    static func attachment(window: UInt64) -> Attachment? {
        guard open(for: HWND(bitPattern: UInt(window))) else { return nil }
        defer { CloseClipboard() }
        let files = copiedFiles()
        if !files.isEmpty { return .files(files) }
        if IsClipboardFormatAvailable(UINT(CF_UNICODETEXT)) { return nil }
        let pngFormat = "PNG".withCString(encodedAs: UTF16.self) { RegisterClipboardFormatW($0) }
        if pngFormat != 0, IsClipboardFormatAvailable(pngFormat), let png = bytes(of: GetClipboardData(pngFormat)) {
            return .png(png)
        }
        if IsClipboardFormatAvailable(UINT(CF_DIB)), let dib = bytes(of: GetClipboardData(UINT(CF_DIB))) {
            return .bitmap(dib)
        }
        let virtual = format(virtualFiles)
        guard IsClipboardFormatAvailable(virtual) else { return nil }
        return .unsaved(names(inDescriptors: bytes(of: GetClipboardData(virtual)) ?? Data()))
    }

    @MainActor
    static func files(window: UInt64) -> [URL] {
        guard open(for: HWND(bitPattern: UInt(window))) else { return [] }
        defer { CloseClipboard() }
        return copiedFiles()
    }

    private static func copiedFiles() -> [URL] {
        guard IsClipboardFormatAvailable(UINT(CF_HDROP)), let handle = GetClipboardData(UINT(CF_HDROP)) else { return [] }
        let drop = HDROP(OpaquePointer(handle))
        return (0..<DragQueryFileW(drop, 0xFFFF_FFFF, nil, 0)).compactMap { index in
            let length = DragQueryFileW(drop, index, nil, 0)
            var buffer = [WCHAR](repeating: 0, count: Int(length) + 1)
            guard DragQueryFileW(drop, index, &buffer, length + 1) > 0 else { return nil }
            return URL(filePath: String(decodingCString: buffer, as: UTF16.self))
        }
    }

    @MainActor
    static func text(window: UInt64) -> String? {
        guard open(for: HWND(bitPattern: UInt(window))) else { return nil }
        defer { CloseClipboard() }
        guard let handle = GetClipboardData(UINT(CF_UNICODETEXT)), let locked = GlobalLock(handle) else { return nil }
        defer { GlobalUnlock(handle) }
        let units = UnsafeBufferPointer(start: locked.assumingMemoryBound(to: WCHAR.self),
                                        count: Int(GlobalSize(handle)) / MemoryLayout<WCHAR>.size)
        return String(decoding: units.prefix { $0 != 0 }, as: UTF16.self)
    }

    @MainActor
    private static func open(for window: HWND?) -> Bool {
        succeeds { OpenClipboard(window) }
    }

    static func succeeds(pause: () -> Void = { Sleep(10) }, _ attempt: () -> Bool) -> Bool {
        for index in 0..<tries {
            if index > 0 { pause() }
            if attempt() { return true }
        }
        return false
    }

    static let tries = 4
    static let concealedName = "ExcludeClipboardContentFromMonitorProcessing"
    static let historyName = "CanIncludeInClipboardHistory"

    @MainActor
    static var holdsConcealed: Bool {
        if IsClipboardFormatAvailable(format(concealedName)) { return true }
        guard IsClipboardFormatAvailable(format(historyName)), OpenClipboard(nil) else { return false }
        defer { CloseClipboard() }
        return refusesHistory(bytes(of: GetClipboardData(format(historyName))))
    }

    static func refusesHistory(_ value: Data?) -> Bool { value.map { $0.prefix(4).allSatisfy { $0 == 0 } } ?? false }

    static func format(_ name: String) -> UINT {
        name.withCString(encodedAs: UTF16.self) { RegisterClipboardFormatW($0) }
    }

    private static func bytes(of handle: HANDLE?) -> Data? {
        guard let handle, let locked = GlobalLock(handle) else { return nil }
        defer { GlobalUnlock(handle) }
        let size = GlobalSize(handle)
        guard size > 0 else { return nil }
        return Data(bytes: locked, count: Int(size))
    }
}
