import Dispatch
import Foundation

final class LineDelimitedProcessChannel: @unchecked Sendable {
    struct Launch: Sendable {
        var executableURL: URL
        var arguments: [String] = []
        var currentDirectoryURL: URL?
        var environment: [String: String]?
        var resourceOwner: TaskResourceOwner?
        var processRegistry: TaskProcessRegistry = .shared
    }

    enum Event: Equatable, Sendable {
        case line(Data)
        case exited(code: Int32, stderr: String)
    }

    let events: AsyncStream<Event>

    private let process: Process
    private let input: FileHandle
    private let output: Output

    init(_ launch: Launch, stderrLimit: Int, lineLimit: Int? = nil, drainGrace: Duration = .seconds(1)) throws {
        let process = Process()
        let stdinPipe = Pipe.childInput()
        let stdoutPipe = Pipe.childOutput()
        let stderrPipe = Pipe.childOutput()
        process.executableURL = launch.executableURL
        process.arguments = launch.arguments
        if let directory = launch.currentDirectoryURL { process.currentDirectoryURL = directory }
        if let environment = launch.environment { process.environment = environment }
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let (events, continuation) = AsyncStream.makeStream(of: Event.self)
        let output = Output(stdout: stdoutPipe.fileHandleForReading, stderr: stderrPipe.fileHandleForReading,
                            stderrLimit: stderrLimit, lineLimit: lineLimit, continuation: continuation,
                            resourceOwner: launch.resourceOwner, processRegistry: launch.processRegistry)
        self.events = events
        self.process = process
        input = stdinPipe.fileHandleForWriting
        self.output = output

        output.startReading()
        process.terminationHandler = { process in
            output.processExited(process.processIdentifier, code: process.terminationStatus, drainGrace: drainGrace)
        }
        do {
            try NativeProcessTree.run(process, asAgent: true)
        } catch {
            output.stopReading()
            throw error
        }
        output.processStarted(process.processIdentifier)
    }

    var isRunning: Bool { process.isRunning }

    var processIdentifier: Int32 { process.processIdentifier }

    var exitCode: Int32? { process.isRunning ? nil : process.terminationStatus }

    var stderrText: String { output.stderrText }

    func write(_ data: Data) throws {
        try input.write(contentsOf: data)
    }

    @discardableResult
    func stop() -> Int32 {
        output.stopReading()
        try? input.close()
        let code = NativeProcessTree.terminate(process: process)
        output.processStopped(process.processIdentifier)
        return code
    }

    func end(after grace: Duration) {
        try? input.close()
        let process = process
        Self.endings.asyncAfter(deadline: .now() + grace / .seconds(1)) {
            NativeProcessTree.terminate(process: process)
        }
    }

    private static let endings = DispatchQueue(label: "Yardlet process channel endings", attributes: .concurrent)

    private final class Output: @unchecked Sendable {
        private static let deadlines = DispatchQueue(label: "Yardlet process channel deadlines")

        private let lock = NSLock()
        private let stdout: FileHandle
        private let stderr: FileHandle
        private let stderrLimit: Int
        private let continuation: AsyncStream<Event>.Continuation
        private let resourceOwner: TaskResourceOwner?
        private let processRegistry: TaskProcessRegistry
        private var lines: LineSplitter
        private var stderrTail = Data()
        private var stdoutEnded = false
        private var stderrEnded = false
        private var exitCode: Int32?
        private var finished = false

        init(stdout: FileHandle, stderr: FileHandle, stderrLimit: Int, lineLimit: Int?,
             continuation: AsyncStream<Event>.Continuation,
             resourceOwner: TaskResourceOwner?, processRegistry: TaskProcessRegistry) {
            self.stdout = stdout
            self.stderr = stderr
            self.stderrLimit = max(0, stderrLimit)
            lines = LineSplitter(limit: lineLimit.map { max(1, $0) })
            self.continuation = continuation
            self.resourceOwner = resourceOwner
            self.processRegistry = processRegistry
        }

        var stderrText: String {
            lock.withLock { Self.text(stderrTail) }
        }

        func startReading() {
            stdout.readChunks({ [self] in accept($0) }, atEnd: { [self] in pipeEnded(stdout: true) })
            stderr.readChunks({ [self] in keep($0) }, atEnd: { [self] in pipeEnded(stdout: false) })
        }

        func processStarted(_ processID: Int32) {
            guard let resourceOwner else { return }
            lock.withLock {
                guard exitCode == nil else { return }
                processRegistry.register(processID, owner: resourceOwner)
            }
        }

        func processStopped(_ processID: Int32) {
            guard let resourceOwner else { return }
            processRegistry.unregister(processID, owner: resourceOwner)
        }

        func processExited(_ processID: Int32, code: Int32, drainGrace: Duration) {
            let published = lock.withLock {
                exitCode = code
                if let resourceOwner { processRegistry.unregister(processID, owner: resourceOwner) }
                publishExitOnceRead()
                return finished
            }
            guard !published else { return }
            Self.deadlines.asyncAfter(deadline: .now() + drainGrace / .seconds(1)) { [self] in
                lock.withLock { end(publishingExit: true) }
            }
        }

        func stopReading() {
            lock.withLock { end(publishingExit: false) }
            stdout.readabilityHandler = nil
            stderr.readabilityHandler = nil
        }

        private func accept(_ chunk: Data) {
            lock.withLock {
                guard !finished else { return }
                for line in lines.append(chunk) { continuation.yield(.line(line)) }
            }
        }

        private func keep(_ chunk: Data) {
            lock.withLock {
                guard !finished else { return }
                stderrTail.append(chunk)
                if stderrTail.count > stderrLimit { stderrTail = Data(stderrTail.suffix(stderrLimit)) }
            }
        }

        private func pipeEnded(stdout: Bool) {
            lock.withLock {
                if stdout { stdoutEnded = true } else { stderrEnded = true }
                publishExitOnceRead()
            }
        }

        private func publishExitOnceRead() {
            guard exitCode != nil, stdoutEnded, stderrEnded else { return }
            end(publishingExit: true)
        }

        private func end(publishingExit: Bool) {
            guard !finished else { return }
            finished = true
            if publishingExit, let exitCode {
                continuation.yield(.exited(code: exitCode, stderr: Self.text(stderrTail)))
            }
            continuation.finish()
        }

        private static func text(_ tail: Data) -> String {
            String(decoding: tail, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}

private struct LineSplitter {
    let limit: Int?
    private var partial = Data()
    private var droppingRestOfLine = false

    init(limit: Int? = nil) {
        self.limit = limit
    }

    mutating func append(_ chunk: Data) -> [Data] {
        let scanned = partial.count
        partial.append(chunk)
        var lines: [Data] = []
        var lineStart = partial.startIndex
        var searchStart = partial.startIndex + scanned
        while let newline = partial[searchStart...].firstIndex(of: 0x0A) {
            if droppingRestOfLine {
                droppingRestOfLine = false
            } else {
                var lineEnd = newline
                if lineEnd > lineStart, partial[lineEnd - 1] == 0x0D { lineEnd -= 1 }
                if let limit, lineEnd - lineStart > limit { lineEnd = lineStart + limit + 1 }
                if lineEnd > lineStart { lines.append(Data(partial[lineStart..<lineEnd])) }
            }
            lineStart = newline + 1
            searchStart = lineStart
        }
        if let limit, !droppingRestOfLine {
            let held = partial.endIndex - lineStart
            let awaitsNewline = held == limit + 1 && partial[partial.endIndex - 1] == 0x0D
            if held > limit, !awaitsNewline {
                lines.append(Data(partial[lineStart..<(lineStart + limit + 1)]))
                droppingRestOfLine = true
            }
        }
        if droppingRestOfLine { lineStart = partial.endIndex }
        if lineStart == partial.endIndex {
            partial = Data()
        } else if lineStart > partial.startIndex {
            partial.removeSubrange(partial.startIndex..<lineStart)
        }
        return lines
    }
}
