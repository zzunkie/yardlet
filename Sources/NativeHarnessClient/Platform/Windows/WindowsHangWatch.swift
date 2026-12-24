import Foundation
import Synchronization
import WinSDK

struct WindowsHang: Equatable, Sendable {
    let began: Date
    let milliseconds: UInt64
    var isOngoing = false

    func line(app: String) -> String {
        let time = began.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true, timeZone: .current))
        return "\(time) main thread busy \(milliseconds) ms\(isOngoing ? " and still busy" : "") (Yardlet \(app))"
    }
}

final class WindowsHangWatch: @unchecked Sendable {
    struct Limits: Sendable {
        var asksAfter: UInt64 = 1_000
        var reportsFrom: UInt64 = 2_000
        var reportsOngoingFrom: UInt64 = 10_000
    }

    private let limits: Limits
    private let report: @Sendable (WindowsHang) -> Void
    private let busySince = Atomic<UInt64>(0)
    private let isParked = Atomic<Bool>(false)
    private let isStopped = Atomic<Bool>(false)
    private let wake = DispatchSemaphore(value: 0)

    init(limits: Limits = Limits(), report: @escaping @Sendable (WindowsHang) -> Void) {
        self.limits = limits
        self.report = report
    }

    static func logging(to file: URL, app: String) -> WindowsHangWatch {
        WindowsHangWatch { hang in
            Task { @MainActor in
                QAEventLog.shared.write("ui: stood still for \(hang.milliseconds) ms\(hang.isOngoing ? " and still did" : "")")
            }
            TaskCoordinationLog.append(Data((hang.line(app: app) + "\n").utf8), to: file)
        }
    }

    func start() -> Bool {
        let window = "STATIC".withCString(encodedAs: UTF16.self) {
            CreateWindowExW(0, $0, nil, 0, 0, 0, 0, 0, HWND(bitPattern: -3), nil, GetModuleHandleW(nil), nil)
        }
        guard let window else { return false }
        let handle = UInt(bitPattern: window)
        let thread = Thread { [self] in watch(handle) }
        thread.name = "Yardlet main thread watch"
        thread.qualityOfService = .userInitiated
        thread.start()
        return true
    }

    func stop() {
        isStopped.store(true, ordering: .sequentiallyConsistent)
        wake.signal()
    }

    func turned(busy: Bool) {
        busySince.store(busy ? max(Self.now(), 1) : 0, ordering: .sequentiallyConsistent)
        if busy, isParked.exchange(false, ordering: .sequentiallyConsistent) { wake.signal() }
    }

    private var hasStopped: Bool { isStopped.load(ordering: .sequentiallyConsistent) }

    private func watch(_ window: UInt) {
        var answered: UInt64 = 0
        while !hasStopped {
            let since = busySince.load(ordering: .sequentiallyConsistent)
            guard since != 0 else {
                park()
                continue
            }
            let now = Self.now()
            if now < since + limits.asksAfter {
                Sleep(DWORD(since + limits.asksAfter - now))
                continue
            }
            ask(window, from: since == answered ? now : since)
            answered = since
            Sleep(DWORD(limits.asksAfter))
        }
    }

    private func park() {
        isParked.store(true, ordering: .sequentiallyConsistent)
        if busySince.load(ordering: .sequentiallyConsistent) == 0
            || !isParked.exchange(false, ordering: .sequentiallyConsistent) {
            wake.wait()
        }
    }

    private func ask(_ window: UInt, from start: UInt64) {
        let asked = Self.now()
        var saidOngoing = false
        while !answers(window) {
            guard !hasStopped, IsWindow(HWND(bitPattern: window)) else { return }
            let length = Self.now() - start
            if !saidOngoing, length >= limits.reportsOngoingFrom {
                saidOngoing = true
                tell(length, isOngoing: true)
            }
        }
        let end = Self.now()
        guard end - start >= limits.reportsFrom, end - asked >= limits.reportsFrom - limits.asksAfter else { return }
        tell(end - start, isOngoing: false)
    }

    private func answers(_ window: UInt) -> Bool {
        var reply: DWORD_PTR = 0
        if SendMessageTimeoutW(HWND(bitPattern: window), UINT(WM_NULL), 0, 0, UINT(SMTO_NORMAL),
                               UINT(limits.reportsFrom), &reply) != 0 { return true }
        if GetLastError() != DWORD(ERROR_TIMEOUT) { Sleep(DWORD(limits.asksAfter)) }
        return false
    }

    private func tell(_ length: UInt64, isOngoing: Bool) {
        guard !hasStopped, !IsDebuggerPresent() else { return }
        report(WindowsHang(began: Date(timeIntervalSinceNow: -Double(length) / 1000), milliseconds: length,
                           isOngoing: isOngoing))
    }

    private static func now() -> UInt64 {
        var time: ULONGLONG = 0
        QueryUnbiasedInterruptTime(&time)
        return UInt64(time) / 10_000
    }
}
