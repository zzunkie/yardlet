import Foundation
import WinSDK

@MainActor
enum WindowsPasswordClipboard {
    static let clearAfter: Duration = .seconds(90)
    private static let tries = 3
    private static let triesAtQuit = 10
    private static let marks = [WindowsClipboard.concealedName, WindowsClipboard.historyName, "CanUploadToCloudClipboard"]
    private static let clearing = WindowsClipboardClearing(after: clearAfter) { clear($0, tries: 1) }

    @discardableResult
    static func copy(_ value: String) -> Bool {
        guard open(tries: tries) else { return false }
        EmptyClipboard()
        let isSet = set(Array(value.utf16) + [0], as: UINT(CF_UNICODETEXT))
        for name in marks { set([DWORD(0)], as: WindowsClipboard.format(name)) }
        CloseClipboard()
        clearing.start(GetClipboardSequenceNumber())
        return isSet
    }

    static func conceal(ifPartOf secrets: [String]) {
        guard !WindowsClipboard.holdsConcealed, let copied = WindowsClipboard.text(window: 0), copied.count >= VaultScrubList.shortest,
              secrets.contains(where: { $0.contains(copied) }) else { return }
        copy(copied)
    }

    static func clearBeforeQuit() {
        clearing.finish { clear($0, tries: triesAtQuit) }
    }

    static func sessionIsBack() {
        clearing.tryAgainNow()
    }

    private static func clear(_ number: DWORD, tries: Int) -> Bool {
        let now = GetClipboardSequenceNumber()
        guard now == number || now == 0 else { return true }
        guard open(tries: tries) else { return false }
        defer { CloseClipboard() }
        let held = GetClipboardSequenceNumber()
        return held == number ? EmptyClipboard() : held != 0
    }

    private static func open(tries: Int) -> Bool {
        for _ in 1..<tries {
            if OpenClipboard(nil) { return true }
            Sleep(10)
        }
        return OpenClipboard(nil)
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
