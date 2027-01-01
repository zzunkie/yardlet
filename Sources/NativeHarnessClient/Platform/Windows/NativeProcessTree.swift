import Foundation
import WinSDK

enum NativeProcessTree {
    static func run(_ process: Process, asAgent: Bool = false) throws {
        let lookup = ExecutableLookup.current, program = process.executableURL
        let environment = lookup.normalized(process.environment ?? ProcessInfo.processInfo.environment)
        if process.environment != nil { process.environment = environment }
        if let executable = process.executableURL,
           let launch = try NPMCommandShim.launch(executable, arguments: process.arguments ?? [],
                                                  searchPath: lookup.searchPath(in: environment), lookup: lookup) {
            process.executableURL = launch.executable
            process.arguments = launch.arguments
        }
        process.arguments = process.arguments.map(WindowsCommandLine.keepingEmptyValues)
        do { try EndedProcesses.shared.run(process) } catch {
            throw WindowsProgramStart.failure(error, of: program, running: process.executableURL, arguments: process.arguments ?? [],
                                              in: process.currentDirectoryURL)
        }
        ProcessJobs.shared.contain(process.processIdentifier)
    }

    static var contained: [Int32: [Int32]] { ProcessJobs.shared.members() }

    static func interrupt(process: Process) {
        terminate(process: process)
    }

    @discardableResult
    static func terminate(process: Process) -> Int32 {
        guard process.isRunning else { return process.terminationStatus }
        if !ProcessJobs.shared.terminate(process.processIdentifier) {
            process.terminate()
        }
        let deadline = ContinuousClock.now + .seconds(2)
        while process.isRunning, ContinuousClock.now < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        return process.isRunning ? -1 : process.terminationStatus
    }
}

private final class EndedProcesses: @unchecked Sendable {
    static let shared = EndedProcesses()
    private static let shortPause: TimeInterval = 1, longPause: TimeInterval = 5

    private struct Held {
        let process: Process
        var hasEnded = false
    }

    private let lock = NSLock()
    private let news = DispatchSemaphore(value: 0)
    private var held: [Held] = []

    private init() {
        let thread = Thread { [self] in watch() }
        thread.name = "Yardlet ended processes"
        thread.qualityOfService = .utility
        thread.start()
    }

    func run(_ process: Process) throws {
        try process.runChild()
        EndWatch.start(for: process) { [self] _ in letGoOnceEnded(process) }
    }

    private func letGoOnceEnded(_ process: Process) {
        lock.withLock { held.append(Held(process: process)) }
        news.signal()
    }

    private func watch() {
        while true {
            news.wait()
            var pause = Self.shortPause
            while lock.withLock({ !held.isEmpty }) {
                Thread.sleep(forTimeInterval: pause)
                let ended = endedBefore()
                for process in ended { process.waitUntilExit() }
                pause = ended.isEmpty ? min(pause * 2, Self.longPause) : Self.shortPause
            }
        }
    }

    private func endedBefore() -> [Process] {
        lock.withLock {
            let ended = held.filter(\.hasEnded).map(\.process)
            held.removeAll(where: \.hasEnded)
            for index in held.indices { held[index].hasEnded = !held[index].process.isRunning }
            return ended
        }
    }
}

private final class ProcessJobs: @unchecked Sendable {
    static let shared = ProcessJobs()

    private struct Handle: @unchecked Sendable {
        let raw: HANDLE
    }

    private struct Job {
        let handle: Handle
        let processID: Int32
    }

    private static let terminatedExitCode: UINT = 0xC000_0009

    private let lock = NSLock()
    private var jobs: [UInt: Job] = [:]
    private var keys: [Int32: UInt] = [:]
    private var nextKey: UInt = 1
    private let port: Handle?

    private init() {
        port = CreateIoCompletionPort(INVALID_HANDLE_VALUE, nil, 0, 1).map { Handle(raw: $0) }
        if let port {
            let thread = Thread { [self] in watch(port) }
            thread.name = "Yardlet process jobs"
            thread.start()
        }
    }

    func contain(_ processID: Int32) {
        guard processID > 0, let job = CreateJobObjectW(nil, nil) else { return }
        var limits = JOBOBJECT_EXTENDED_LIMIT_INFORMATION()
        limits.BasicLimitInformation.LimitFlags = DWORD(JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE)
        guard SetInformationJobObject(job, JobObjectExtendedLimitInformation, &limits,
                                      DWORD(MemoryLayout<JOBOBJECT_EXTENDED_LIMIT_INFORMATION>.size)) else {
            CloseHandle(job)
            return
        }
        let key: UInt = lock.withLock {
            let key = nextKey
            nextKey += 1
            jobs[key] = Job(handle: Handle(raw: job), processID: processID)
            keys[processID] = key
            return key
        }
        if let port {
            var association = JOBOBJECT_ASSOCIATE_COMPLETION_PORT()
            association.CompletionKey = UnsafeMutableRawPointer(bitPattern: key)
            association.CompletionPort = port.raw
            _ = SetInformationJobObject(job, JobObjectAssociateCompletionPortInformation, &association,
                                        DWORD(MemoryLayout<JOBOBJECT_ASSOCIATE_COMPLETION_PORT>.size))
        }
        var assigned = false
        if let target = OpenProcess(DWORD(PROCESS_SET_QUOTA | PROCESS_TERMINATE), false, DWORD(processID)) {
            assigned = AssignProcessToJobObject(job, target)
            CloseHandle(target)
        }
        if !assigned { release(key) }
    }

    func terminate(_ processID: Int32) -> Bool {
        let job: Handle? = lock.withLock {
            guard let key = keys.removeValue(forKey: processID) else { return nil }
            return jobs.removeValue(forKey: key)?.handle
        }
        guard let job else { return false }
        TerminateJobObject(job.raw, Self.terminatedExitCode)
        CloseHandle(job.raw)
        return true
    }

    func members() -> [Int32: [Int32]] {
        lock.withLock {
            var members: [Int32: [Int32]] = [:]
            for job in jobs.values { members[job.processID, default: []] += Self.processes(in: job.handle.raw) }
            return members
        }
    }

    private static func processes(in job: HANDLE) -> [Int32] {
        let listed = MemoryLayout<DWORD>.stride, first = 2 * MemoryLayout<DWORD>.stride, stride = MemoryLayout<ULONG_PTR>.stride
        var capacity = 64
        while capacity <= 16_384 {
            var buffer = [UInt8](repeating: 0, count: first + capacity * stride)
            if QueryInformationJobObject(job, JobObjectBasicProcessIdList, &buffer, DWORD(buffer.count), nil) {
                return buffer.withUnsafeBytes { bytes in
                    (0..<min(Int(bytes.loadUnaligned(fromByteOffset: listed, as: DWORD.self)), capacity)).map {
                        Int32(truncatingIfNeeded: bytes.loadUnaligned(fromByteOffset: first + $0 * stride, as: ULONG_PTR.self))
                    }
                }
            }
            guard GetLastError() == DWORD(ERROR_MORE_DATA) else { return [] }
            capacity *= 4
        }
        return []
    }

    private func release(_ key: UInt) {
        let job: Handle? = lock.withLock {
            guard let job = jobs.removeValue(forKey: key) else { return nil }
            if keys[job.processID] == key { keys[job.processID] = nil }
            return job.handle
        }
        if let job { CloseHandle(job.raw) }
    }

    private func watch(_ port: Handle) {
        var message: DWORD = 0
        var key: ULONG_PTR = 0
        var overlapped: LPOVERLAPPED?
        while true {
            guard GetQueuedCompletionStatus(port.raw, &message, &key, &overlapped, INFINITE) else {
                if overlapped == nil { return }
                continue
            }
            if message == DWORD(JOB_OBJECT_MSG_ACTIVE_PROCESS_ZERO) { release(UInt(key)) }
        }
    }
}
