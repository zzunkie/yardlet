import Foundation
import WinSDK

@MainActor
enum WindowsPasswordClipboard {
    static let clearAfter: Duration = .seconds(90)
    private static let tryAgainAfter: Duration = .seconds(1)
    private static let tries = 10
    private static let marks = [WindowsClipboard.concealedName, WindowsClipboard.historyName, "CanUploadToCloudClipboard"]
    private static var pending: DWORD?

    @discardableResult
    static func copy(_ value: String) -> Bool {
        guard open() else { return false }
        EmptyClipboard()
        let isSet = set(Array(value.utf16) + [0], as: UINT(CF_UNICODETEXT))
        for name in marks { set([DWORD(0)], as: WindowsClipboard.format(name)) }
        CloseClipboard()
        clearLater()
        return isSet
    }

    static func conceal(ifPartOf secrets: [String]) {
        guard !WindowsClipboard.holdsConcealed, let copied = WindowsClipboard.text(window: 0), copied.count >= VaultScrubList.shortest,
              secrets.contains(where: { $0.contains(copied) }) else { return }
        copy(copied)
    }

    static func clearPending() {
        guard let number = pending else { return }
        if GetClipboardSequenceNumber() == number {
            guard open() else { return }
            if GetClipboardSequenceNumber() == number { EmptyClipboard() }
            CloseClipboard()
        }
        pending = nil
    }

    private static func open() -> Bool {
        for _ in 0..<tries {
            if OpenClipboard(nil) { return true }
            Sleep(10)
        }
        return OpenClipboard(nil)
    }

    private static func clearLater() {
        let number = GetClipboardSequenceNumber()
        pending = number
        Task {
            try? await Task.sleep(for: clearAfter)
            while pending == number {
                clearPending()
                if pending == number { try? await Task.sleep(for: tryAgainAfter) }
            }
        }
    }

    @discardableResult
    private static func set<Element>(_ values: [Element], as format: UINT) -> Bool {
        let size = values.count * MemoryLayout<Element>.stride
        guard format != 0, let memory = GlobalAlloc(UINT(GMEM_MOVEABLE), SIZE_T(size)) else { return false }
        guard let locked = GlobalLock(memory) else {
            GlobalFree(memory)
            return false
        }
        values.withUnsafeBytes { locked.copyMemory(from: $0.baseAddress!, byteCount: size) }
        GlobalUnlock(memory)
        guard SetClipboardData(format, memory) != nil else {
            GlobalFree(memory)
            return false
        }
        return true
    }
}
