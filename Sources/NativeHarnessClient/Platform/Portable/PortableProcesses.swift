import Foundation

enum NativeProcessTree {
    static func run(_ process: Process, asAgent: Bool = false) throws {
        try process.runChild()
    }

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
