import Foundation
import WinSDK

final class WindowsPseudoConsole: @unchecked Sendable {
    struct Failure: LocalizedError {
        let code: DWORD
        var program: String?
        var errorDescription: String? { WindowsErrorWords.sentence(code, about: program) }
    }

    private static let consoleAttribute: DWORD_PTR = 0x0002_0016
    private static let endedByYardlet: UINT = 0xC000_013A

    static var isScreenReaderOn: Bool {
        var isOn = WindowsBool(false)
        return SystemParametersInfoW(UINT(SPI_GETSCREENREADER), 0, &isOn, 0) && isOn.boolValue
    }

    let processID: Int32
    private let input: HANDLE
    private let output: HANDLE
    private let process: HANDLE
    private let lock = NSLock()
    private var console: HPCON?
    private let tree: WindowsConsoleTree?
    private let writes = DispatchQueue(label: "Yardlet terminal input")
    private let readerEnded = DispatchSemaphore(value: 0)

    init(program: String, arguments: [String], environment: [String: String], folder: String, size: TerminalGrid,
         endsTree: Bool = false) throws {
        var inputEnds: (read: HANDLE?, write: HANDLE?) = (nil, nil)
        var outputEnds: (read: HANDLE?, write: HANDLE?) = (nil, nil)
        guard CreatePipe(&inputEnds.read, &inputEnds.write, nil, 0) else { throw Failure(code: GetLastError()) }
        guard CreatePipe(&outputEnds.read, &outputEnds.write, nil, 0) else {
            let code = GetLastError()
            CloseHandle(inputEnds.read)
            CloseHandle(inputEnds.write)
            throw Failure(code: code)
        }
        var console: HPCON?
        let status = CreatePseudoConsole(Self.coordinates(size), inputEnds.read, outputEnds.write, 0, &console)
        CloseHandle(inputEnds.read)
        CloseHandle(outputEnds.write)
        do {
            guard status >= 0, let console else { throw Failure(code: DWORD(bitPattern: status)) }
            let started = try Self.start(program: program, arguments: arguments, environment: environment, folder: folder,
                                         console: console, holdsTree: endsTree)
            guard let input = inputEnds.write, let output = outputEnds.read else { throw Failure(code: DWORD(ERROR_INVALID_HANDLE)) }
            self.input = input
            self.output = output
            process = started.handle
            processID = started.id
            tree = started.tree
            self.console = console
        } catch {
            if let console { ClosePseudoConsole(console) }
            CloseHandle(inputEnds.write)
            CloseHandle(outputEnds.read)
            throw error
        }
    }

    deinit {
        CloseHandle(input)
        CloseHandle(output)
        CloseHandle(process)
    }

    func follow(output onOutput: @escaping @Sendable ([UInt8]) -> Void, exit onExit: @escaping @Sendable (Int32) -> Void) {
        WindowsThread.start("Yardlet terminal output") { [self] in
            var buffer = [UInt8](repeating: 0, count: 32_768)
            while true {
                var count: DWORD = 0
                guard ReadFile(output, &buffer, DWORD(buffer.count), &count, nil), count > 0 else { break }
                onOutput(Array(buffer[..<Int(count)]))
            }
            readerEnded.signal()
        }
        WindowsThread.start("Yardlet terminal exit") { [self] in
            WaitForSingleObject(process, INFINITE)
            var code: DWORD = 0
            GetExitCodeProcess(process, &code)
            close()
            readerEnded.wait()
            onExit(Int32(bitPattern: code))
        }
    }

    func write(_ bytes: [UInt8]) {
        writes.async { [self] in
            var sent = 0
            while sent < bytes.count {
                var count: DWORD = 0
                let done = bytes[sent...].withUnsafeBytes { WriteFile(input, $0.baseAddress, DWORD($0.count), &count, nil) }
                guard done, count > 0 else { return }
                sent += Int(count)
            }
        }
    }

    func resize(_ size: TerminalGrid) {
        lock.withLock {
            guard let console else { return }
            _ = ResizePseudoConsole(console, Self.coordinates(size))
        }
    }

    func stop() {
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            close()
            if WaitForSingleObject(process, 3_000) != WAIT_OBJECT_0 { TerminateProcess(process, Self.endedByYardlet) }
            tree?.end(Self.endedByYardlet)
        }
    }

    func endNow() {
        tree?.end(Self.endedByYardlet)
        TerminateProcess(process, Self.endedByYardlet)
        stop()
    }

    var hasEnded: Bool { WaitForSingleObject(process, 0) == WAIT_OBJECT_0 }

    func discard() {
        follow(output: { _ in }, exit: { _ in })
        stop()
    }

    private func close() {
        let console = lock.withLock {
            defer { self.console = nil }
            return self.console
        }
        if let console { ClosePseudoConsole(console) }
    }

    private static func coordinates(_ size: TerminalGrid) -> COORD {
        let size = TerminalGrid.allowed(columns: size.columns, rows: size.rows)
        return COORD(X: SHORT(size.columns), Y: SHORT(size.rows))
    }

    private static func start(program: String, arguments: [String], environment: [String: String], folder: String,
                              console: HPCON, holdsTree: Bool) throws -> (handle: HANDLE, id: Int32, tree: WindowsConsoleTree?) {
        var length: SIZE_T = 0
        _ = InitializeProcThreadAttributeList(nil, 1, 0, &length)
        let memory = UnsafeMutableRawPointer.allocate(byteCount: Int(length), alignment: 16)
        defer { memory.deallocate() }
        let attributes = LPPROC_THREAD_ATTRIBUTE_LIST(memory)
        guard InitializeProcThreadAttributeList(attributes, 1, 0, &length) else { throw Failure(code: GetLastError()) }
        defer { DeleteProcThreadAttributeList(attributes) }
        guard UpdateProcThreadAttribute(attributes, 0, consoleAttribute, console, SIZE_T(MemoryLayout<HPCON>.size), nil, nil) else {
            throw Failure(code: GetLastError())
        }
        var startup = STARTUPINFOEXW()
        startup.StartupInfo.cb = DWORD(MemoryLayout<STARTUPINFOEXW>.size)
        startup.StartupInfo.dwFlags = DWORD(STARTF_USESTDHANDLES)
        startup.lpAttributeList = attributes
        var line = Array(WindowsCommandLine.joined([program] + arguments).utf16) + [0]
        var block = WindowsEnvironmentBlock.words(environment)
        var information = PROCESS_INFORMATION()
        let flags = DWORD(EXTENDED_STARTUPINFO_PRESENT) | DWORD(CREATE_UNICODE_ENVIRONMENT)
            | DWORD(holdsTree ? CREATE_SUSPENDED : CREATE_DEFAULT_ERROR_MODE)
        _ = SetConsoleCtrlHandler(nil, false)
        let started = program.withCString(encodedAs: UTF16.self) { application in
            folder.withCString(encodedAs: UTF16.self) { folder in
                block.withUnsafeMutableBufferPointer { values in
                    withUnsafeMutablePointer(to: &startup) { startup in
                        CreateProcessW(application, &line, nil, nil, false,
                                       flags, values.baseAddress,
                                       folder, UnsafeMutableRawPointer(startup).assumingMemoryBound(to: STARTUPINFOW.self),
                                       &information)
                    }
                }
            }
        }
        guard started, let process = information.hProcess else {
            throw Failure(code: GetLastError(), program: PathRules.windows.names(program).last)
        }
        let tree = holdsTree ? WindowsConsoleTree(holding: process) : nil
        if let thread = information.hThread {
            if holdsTree { ResumeThread(thread) }
            CloseHandle(thread)
        }
        return (process, Int32(bitPattern: information.dwProcessId), tree)
    }
}

enum WindowsEnvironmentBlock {
    static func words(_ environment: [String: String]) -> [UInt16] {
        var block: [UInt16] = []
        for name in environment.keys.sorted(by: { $0.uppercased() < $1.uppercased() }) {
            block += Array("\(name)=\(environment[name] ?? "")".utf16) + [0]
        }
        return block + [0]
    }
}

final class TerminalOutputBuffer: @unchecked Sendable {
    private let condition = NSCondition()
    private let limit: Int
    private var bytes: [UInt8] = []
    private var isClosed = false
    private var isAnnounced = false

    init(limit: Int = 262_144) {
        self.limit = limit
    }

    func append(_ more: [UInt8]) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        while bytes.count >= limit, !isClosed { condition.wait() }
        guard !isClosed else { return false }
        bytes += more
        defer { isAnnounced = true }
        return !isAnnounced
    }

    func take(atMost count: Int) -> (bytes: [UInt8], hasMore: Bool) {
        condition.lock()
        defer { condition.unlock() }
        let taken = Array(bytes.prefix(count))
        bytes.removeFirst(taken.count)
        isAnnounced = !bytes.isEmpty
        condition.broadcast()
        return (taken, !bytes.isEmpty)
    }

    func close() {
        condition.lock()
        isClosed = true
        bytes = []
        condition.broadcast()
        condition.unlock()
    }
}
