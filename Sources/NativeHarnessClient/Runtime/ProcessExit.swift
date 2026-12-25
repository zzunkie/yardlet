import Dispatch
import Foundation
#if os(Windows)
import WinSDK
#endif

final class ProcessExit: @unchecked Sendable {
    private static let deadlines = DispatchQueue(label: "Yardlet process exit deadlines")

    struct End: Sendable {
        let status: Int32
        let endedItself: Bool
    }

    private let lock = NSLock()
    private var ending: End?
    private var waiters: [Int: @Sendable () -> Void] = [:]
    private var nextWaiter = 0

    convenience init(running process: Process, asAgent: Bool = false) throws {
        try self.init(of: process) { try NativeProcessTree.run($0, asAgent: asAgent) }
    }

    init(of process: Process, start: (Process) throws -> Void) throws {
        #if os(Windows)
        try start(process)
        EndWatch.start(for: process) { [self] in end($0) }
        #else
        process.terminationHandler = { [self] in end(End(of: $0)) }
        do { try start(process) } catch {
            process.terminationHandler = nil
            throw error
        }
        #endif
    }

    var end: End? { lock.withLock { ending } }

    var hasEnded: Bool { end != nil }

    var status: Int32 { end?.status ?? -1 }

    func wait(timeout: Duration) async -> Bool {
        await withCheckedContinuation { continuation in
            guard let id = addWaiter({ continuation.resume(returning: true) }) else {
                return continuation.resume(returning: true)
            }
            Self.deadlines.asyncAfter(deadline: .now() + Self.seconds(timeout)) { [self] in
                if removeWaiter(id) { continuation.resume(returning: false) }
            }
        }
    }

    func waitBlockingThread(timeout: Duration) -> Bool {
        let semaphore = DispatchSemaphore(value: 0)
        guard let id = addWaiter({ semaphore.signal() }) else { return true }
        if semaphore.wait(timeout: .now() + Self.seconds(timeout)) == .success { return true }
        if removeWaiter(id) { return false }
        semaphore.wait()
        return true
    }

    func whenEnded(_ action: @escaping @Sendable () -> Void) {
        if addWaiter(action) == nil { action() }
    }

    func whenEnded(after delay: Duration, _ action: @escaping @Sendable () -> Void) {
        whenEnded { Self.deadlines.asyncAfter(deadline: .now() + Self.seconds(delay), execute: action) }
    }

    private func addWaiter(_ waiter: @escaping @Sendable () -> Void) -> Int? {
        lock.lock()
        defer { lock.unlock() }
        guard ending == nil else { return nil }
        let id = nextWaiter
        nextWaiter += 1
        waiters[id] = waiter
        return id
    }

    private func removeWaiter(_ id: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return waiters.removeValue(forKey: id) != nil
    }

    private func end(_ end: End) {
        lock.lock()
        let waiting = ending == nil ? Array(waiters.values) : []
        ending = ending ?? end
        waiters.removeAll()
        lock.unlock()
        for waiter in waiting { waiter() }
    }

    private static func seconds(_ duration: Duration) -> Double {
        let (seconds, attoseconds) = duration.components
        return Double(seconds) + Double(attoseconds) / 1e18
    }
}

extension ProcessExit.End {
    init(of process: Process) {
        self.init(status: process.terminationStatus, endedItself: process.terminationReason == .exit)
    }
}

#if os(Windows)
final class EndWatch: @unchecked Sendable {
    private let program: HANDLE
    private let tell: @Sendable (ProcessExit.End) -> Void

    private init(_ program: HANDLE, _ tell: @escaping @Sendable (ProcessExit.End) -> Void) {
        self.program = program
        self.tell = tell
    }

    deinit { CloseHandle(program) }

    static func start(for process: Process, _ tell: @escaping @Sendable (ProcessExit.End) -> Void) {
        let access = DWORD(SYNCHRONIZE) | DWORD(PROCESS_QUERY_LIMITED_INFORMATION)
        if process.isRunning, let program = OpenProcess(access, false, DWORD(process.processIdentifier)) {
            let watch = EndWatch(program, tell)
            if process.isRunning, watch.begin() { return }
        }
        if process.isRunning { process.terminationHandler = { tell(.init(of: $0)) } }
        if !process.isRunning { tell(.init(of: process)) }
    }

    private func begin() -> Bool {
        let context = Unmanaged.passRetained(self)
        guard let wait = CreateThreadpoolWait({ _, context, wait, _ in
            if let wait { CloseThreadpoolWait(wait) }
            if let context { Unmanaged<EndWatch>.fromOpaque(context).takeRetainedValue().ended() }
        }, context.toOpaque(), nil) else {
            context.release()
            return false
        }
        SetThreadpoolWait(wait, program, nil)
        return true
    }

    private func ended() {
        var code: DWORD = 0
        GetExitCodeProcess(program, &code)
        let failed = code == 3 || [0x8000_0000, 0xC000_0000, 0xE000_0000].contains(code & 0xF000_0000)
        tell(.init(status: failed ? Int32(code & 0x3FFF_FFFF) : Int32(bitPattern: UInt32(code)), endedItself: !failed))
    }
}
#endif
