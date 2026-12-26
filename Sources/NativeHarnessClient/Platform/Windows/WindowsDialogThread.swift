import Foundation
import Synchronization
import WinSDK

@MainActor
final class WindowsDialogThread {
    private final class Place: Sendable {
        let thread = Atomic<UInt32>(0)
        let isCancelled = Atomic<Bool>(false)
    }

    private static var open: [UInt64: WindowsDialogThread] = [:]
    private static let closingPause: Duration = .milliseconds(100)
    nonisolated private static let dialogClass = "#32770"

    private let place = Place()
    private var answer: CheckedContinuation<[URL]?, Never>?

    static func ask(over window: UInt64, _ show: @escaping @Sendable (HWND?) -> [URL]?) async -> [URL]? {
        guard open[window] == nil, window == 0 || IsWindow(HWND(bitPattern: UInt(window))) else {
            QAEventLog.shared.write("file dialog: not opened")
            return nil
        }
        let dialog = WindowsDialogThread()
        open[window] = dialog
        QAEventLog.shared.write("file dialog: opened")
        return await withCheckedContinuation { continuation in
            dialog.answer = continuation
            dialog.start(over: window, show)
        }
    }

    static func isOpen(over window: UInt64) -> Bool { open[window] != nil }

    static func cancel(over window: UInt64) { open[window]?.cancel(over: window) }

    static func cancelAll() {
        for (window, dialog) in open { dialog.cancel(over: window) }
    }

    private func start(over window: UInt64, _ show: @escaping @Sendable (HWND?) -> [URL]?) {
        let place = place
        WindowsThread.start("Yardlet file dialog") {
            let chosen = Self.run(place, over: window, show)
            Task { @MainActor in self.ended(chosen, over: window) }
        }
    }

    nonisolated private static func run(_ place: Place, over window: UInt64,
                                        _ show: @Sendable (HWND?) -> [URL]?) -> [URL]? {
        let started = CoInitializeEx(nil, DWORD(COINIT_APARTMENTTHREADED.rawValue | COINIT_DISABLE_OLE1DDE.rawValue))
        guard started >= 0 else { return nil }
        defer { CoUninitialize() }
        place.thread.store(GetCurrentThreadId(), ordering: .sequentiallyConsistent)
        defer { place.thread.store(0, ordering: .sequentiallyConsistent) }
        guard !place.isCancelled.load(ordering: .sequentiallyConsistent) else { return nil }
        return show(HWND(bitPattern: UInt(window)))
    }

    private func ended(_ chosen: [URL]?, over window: UInt64) {
        Self.open[window] = nil
        QAEventLog.shared.write("file dialog: closed, \(chosen?.count ?? 0) chosen")
        give(chosen)
    }

    private func give(_ chosen: [URL]?) {
        answer?.resume(returning: chosen)
        answer = nil
    }

    private func cancel(over window: UInt64) {
        guard !place.isCancelled.exchange(true, ordering: .sequentiallyConsistent) else { return }
        QAEventLog.shared.write("file dialog: cancelled")
        give(nil)
        Task {
            while Self.open[window] === self {
                Self.closeWindows(of: place.thread.load(ordering: .sequentiallyConsistent))
                try? await Task.sleep(for: Self.closingPause)
            }
        }
    }

    private static func closeWindows(of thread: UInt32) {
        guard thread != 0 else { return }
        _ = EnumThreadWindows(thread, { window, _ in
            var name = [WCHAR](repeating: 0, count: 16)
            let length = GetClassNameW(window, &name, Int32(name.count))
            if String(decoding: name.prefix(Int(length)), as: UTF16.self) == WindowsDialogThread.dialogClass,
               IsWindowVisible(window), IsWindowEnabled(window) {
                _ = PostMessageW(window, UINT(WM_CLOSE), 0, 0)
            }
            return true
        }, 0)
    }
}
