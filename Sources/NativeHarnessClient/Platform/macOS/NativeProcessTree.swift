import Darwin
import Foundation

enum NativeProcessTree {
    static func run(_ process: Process, asAgent: Bool = false) throws {
        if asAgent {
            try AgentLaunch.run(process, helper: AgentLaunch.helper)
        } else {
            try process.run()
        }
    }

    static func interrupt(process: Process) {
        process.interrupt()
    }

    static func terminate(rootPID: pid_t) {
        guard rootPID > 0 else { return }

        let descendants = descendantProcessIDs(of: rootPID)
        signalTermination(rootPID: rootPID, descendants: descendants)

        var status: Int32 = 0
        _ = Darwin.waitpid(rootPID, &status, 0)
    }

    static func terminatePTYSession(_ sessionID: pid_t) {
        guard sessionID > 1, sessionID != getsid(0) else { return }
        for _ in 0..<3 {
            let needed = proc_listallpids(nil, 0)
            guard needed > 0 else { return }
            var pids = [pid_t](repeating: 0, count: Int(needed) + 64)
            let count = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
            let owned = pids.prefix(Int(max(0, count))).filter { $0 > 1 && getsid($0) == sessionID }
            guard !owned.isEmpty else { return }
            for pid in owned {
                if getsid(pid) == sessionID { _ = Darwin.kill(pid, SIGHUP) }
                if getsid(pid) == sessionID { _ = Darwin.kill(pid, SIGKILL) }
            }
            Darwin.usleep(10_000)
        }
    }

    @discardableResult
    static func terminate(process: Process) -> Int32 {
        guard process.isRunning else { return process.terminationStatus }
        let rootPID = process.processIdentifier
        let descendants = descendantProcessIDs(of: rootPID)
        signalTermination(rootPID: rootPID, descendants: descendants)
        let deadline = ContinuousClock.now + .seconds(2)
        while process.isRunning, ContinuousClock.now < deadline {
            Darwin.usleep(10_000)
        }
        return process.isRunning ? -1 : process.terminationStatus
    }

    private static func signalTermination(rootPID: pid_t, descendants: [pid_t]) {
        var pending = descendants
        var consecutiveEmptyScans = 0
        for _ in 0..<6 {
            for pid in pending.reversed() {
                _ = Darwin.kill(pid, SIGHUP)
                _ = Darwin.kill(pid, SIGKILL)
            }
            Darwin.usleep(10_000)
            pending = descendantProcessIDs(of: rootPID)
            consecutiveEmptyScans = pending.isEmpty ? consecutiveEmptyScans + 1 : 0
            if consecutiveEmptyScans >= 2 { break }
        }

        _ = Darwin.kill(-rootPID, SIGHUP)
        _ = Darwin.kill(rootPID, SIGHUP)
        _ = Darwin.kill(-rootPID, SIGKILL)
        _ = Darwin.kill(rootPID, SIGKILL)
    }

    static func descendantProcessIDs(of rootPID: pid_t) -> [pid_t] {
        guard rootPID > 0 else { return [] }

        var pending = [rootPID]
        var seen: Set<pid_t> = [rootPID]
        var descendants: [pid_t] = []

        while !pending.isEmpty {
            let parentPID = pending.removeFirst()
            var capacity = 32
            var childIDs: [pid_t] = []

            for _ in 0..<4 {
                var buffer = [pid_t](repeating: 0, count: capacity)
                let result = buffer.withUnsafeMutableBytes { rawBuffer in
                    proc_listchildpids(
                        parentPID,
                        rawBuffer.baseAddress,
                        Int32(rawBuffer.count)
                    )
                }
                guard result > 0 else { break }

                let count = min(Int(result), buffer.count)
                childIDs = Array(buffer.prefix(count).filter { $0 > 0 })
                if Int(result) < capacity || capacity >= 4_096 { break }
                capacity *= 2
            }

            for childPID in childIDs where seen.insert(childPID).inserted {
                descendants.append(childPID)
                pending.append(childPID)
            }
        }

        return descendants
    }
}
