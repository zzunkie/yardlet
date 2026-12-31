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
    private let exit: ProcessExit
    private let input: FileHandle
    private let output: Output
    private let writes = DispatchQueue(label: "Yardlet process channel input")
    private let lock = NSLock()
    private let waitingLimit: Int
    private var waiting: [Data] = []
    private var waitingBytes = 0
    private var isInputClosed = false

    init(_ launch: Launch, stderrLimit: Int, lineLimit: Int? = nil, waitingLimit: Int = 64 * 1024 * 1024,
         drainGrace: Duration = .seconds(1), errorLineLimit: Int = 4_096,
         onErrorLine: (@Sendable (Data) -> Void)? = nil) throws {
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
                            resourceOwner: launch.resourceOwner, processRegistry: launch.processRegistry,
                            errorLineLimit: errorLineLimit, onErrorLine: onErrorLine)
        self.events = events
        self.process = process
        input = stdinPipe.fileHandleForWriting
        self.output = output
        self.waitingLimit = waitingLimit

        output.startReading()
        do { exit = try ProcessExit(running: process, asAgent: true) } catch {
            output.stopReading()
            throw error
        }
        let processID = process.processIdentifier
        output.processStarted(processID)
        exit.whenEnded { [exit] in output.processExited(processID, code: exit.status, drainGrace: drainGrace) }
        exit.whenEnded { [weak self] in self?.closeInput(droppingWaiting: true) }
    }

    var isRunning: Bool { !exit.hasEnded }

    var processIdentifier: Int32 { process.processIdentifier }

    var exitCode: Int32? { exit.end?.status }

    var stderrText: String { output.stderrText }

    var lastWords: String { output.lastWords }

    func write(_ data: Data) throws {
        try lock.withLock {
            guard isRunning, !isInputClosed else {
                throw HarnessAdapterError.processExited(code: exitCode ?? -1, message: stderrText)
            }
            guard waitingBytes <= waitingLimit else {
                throw HarnessAdapterError.processExited(code: -1, message: L10n.string("Timed out"))
            }
            waiting.append(data)
            waitingBytes += data.count
            writes.async { [self] in writeNext() }
        }
    }

    private func writeNext() {
        guard let data = lock.withLock({ waiting.isEmpty ? nil : waiting.removeFirst() }) else { return }
        do { try input.write(contentsOf: data) } catch {
            closeInput(droppingWaiting: true)
            end(after: .seconds(1))
        }
        lock.withLock { waitingBytes -= data.count }
    }

    private func closeInput(droppingWaiting: Bool) {
        lock.withLock {
            if droppingWaiting { waiting = [] }
            guard !isInputClosed else { return }
            isInputClosed = true
            writes.async { [input] in try? input.close() }
        }
    }

    @discardableResult
    func stop() -> Int32 {
        output.stopReading()
        closeInput(droppingWaiting: true)
        let code = NativeProcessTree.terminate(process: process)
        output.processStopped(process.processIdentifier)
        return code
    }

    func end(after grace: Duration) {
        let process = process
        Self.endings.asyncAfter(deadline: .now() + grace / .seconds(1)) {
            NativeProcessTree.terminate(process: process)
        }
        closeInput(droppingWaiting: false)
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
        private let onErrorLine: (@Sendable (Data) -> Void)?
        private var lines: LineSplitter
        private var errorLines: LineSplitter
        private var stderrTail = Data()
        private var recentErrors: LastWords
        private var exitTime: ContinuousClock.Instant?
        private var stdoutEnded = false
        private var stderrEnded = false
        private var exitCode: Int32?
        private var finished = false

        init(stdout: FileHandle, stderr: FileHandle, stderrLimit: Int, lineLimit: Int?,
             continuation: AsyncStream<Event>.Continuation,
             resourceOwner: TaskResourceOwner?, processRegistry: TaskProcessRegistry,
             errorLineLimit: Int, onErrorLine: (@Sendable (Data) -> Void)?) {
            self.stdout = stdout
            self.stderr = stderr
            self.stderrLimit = max(0, stderrLimit)
            recentErrors = LastWords(limit: self.stderrLimit)
            lines = LineSplitter(limit: lineLimit.map { max(1, $0) })
            errorLines = LineSplitter(limit: max(1, errorLineLimit))
            self.onErrorLine = onErrorLine
            self.continuation = continuation
            self.resourceOwner = resourceOwner
            self.processRegistry = processRegistry
        }

        var stderrText: String {
            lock.withLock { Self.text(stderrTail) }
        }

        var lastWords: String {
            lock.withLock { recentErrors.text(before: exitTime ?? .now) }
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
                exitTime = .now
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
                stderrTail = LastWords.tail(of: stderrTail + chunk, stderrLimit)
                recentErrors.add(chunk, at: .now)
                if let onErrorLine { errorLines.append(chunk).forEach(onErrorLine) }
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
            PrintedErrors.text(tail).trimmingCharacters(in: .whitespacesAndNewlines)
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
