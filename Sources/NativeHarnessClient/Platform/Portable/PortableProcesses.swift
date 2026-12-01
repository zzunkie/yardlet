import Foundation

/// Ending a process Yardlet started, with Foundation alone: the process is asked to end, and what
/// it started is left to end with it. A platform's own layer also ends the descendants; the Windows
/// app has its own (Platform/Windows/NativeProcessTree.swift).
enum NativeProcessTree {
    /// Starts a process Yardlet may end with `terminate(process:)`; here it just runs. `asAgent` matters on the Mac
    /// alone, where an agent asks for macOS's privacy permissions as Yardlet Agents.
    static func run(_ process: Process, asAgent: Bool = false) throws {
        try process.run()
    }

    /// Stops a process the way Control-C would (SIGINT), for a CLI whose turn is the process itself.
    static func interrupt(process: Process) {
        process.interrupt()
    }

    @discardableResult
    static func terminate(process: Process) -> Int32 {
        guard process.isRunning else { return process.terminationStatus }
        process.terminate()
        let deadline = ContinuousClock.now + .seconds(2)
        while process.isRunning, ContinuousClock.now < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        return process.isRunning ? -1 : process.terminationStatus
    }
}
