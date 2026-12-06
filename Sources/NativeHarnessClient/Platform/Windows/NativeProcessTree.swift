import Foundation
import WinSDK

enum NativeProcessTree {
    static func run(_ process: Process, asAgent: Bool = false) throws {
        let lookup = ExecutableLookup.current
        let environment = lookup.normalized(process.environment ?? ProcessInfo.processInfo.environment)
        if process.environment != nil { process.environment = environment }
        if let executable = process.executableURL,
           let launch = try NPMCommandShim.launch(executable, arguments: process.arguments ?? [],
                                                  searchPath: lookup.searchPath(in: environment), lookup: lookup) {
            process.executableURL = launch.executable
            process.arguments = launch.arguments
        }
        try process.run()
        ProcessJobs.shared.contain(process.processIdentifier)
    }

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
