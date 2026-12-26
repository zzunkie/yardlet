import Crypto
import Foundation

protocol LoopbackSocket: AnyObject, Sendable {
    func read() async throws -> Data
    func write(_ data: Data) async throws
    func close()
}

protocol LoopbackSocketOpening: Sendable {
    func open(port: Int) async throws -> any LoopbackSocket
}

protocol ScrcpyServerProcess: AnyObject, Sendable {
    var isRunning: Bool { get }
    var output: String { get }
    func terminate()
}

typealias ScrcpyServerStarter = @Sendable (URL, [String]) throws -> any ScrcpyServerProcess

actor ScrcpySession {
    let serial: String
    private let adb: URL
    private let serverFile: URL
    private let video: ScrcpyVideoOptions
    private let runner: any CLICommandRunning
    private let sockets: any LoopbackSocketOpening
    private let startServerProcess: ScrcpyServerStarter
    private let checkServerFile: @Sendable (URL) throws -> Void
    private let scid = UInt32.random(in: 0...0x7FFF_FFFF)

    private var server: (any ScrcpyServerProcess)?
    private var tunnelPort: Int?
    private var videoSocket: (any LoopbackSocket)?
    private var controlSocket: (any LoopbackSocket)?
    private var readers: [Task<Void, Never>] = []
    private var ended = false
    private var endHandler: (@Sendable (String?) -> Void)?

    private(set) var deviceName: String?
    private(set) var frameSize: (width: Int, height: Int)?

    init(adb: URL, serial: String, serverFile: URL, video: ScrcpyVideoOptions = ScrcpyVideoOptions(),
         runner: any CLICommandRunning = LiveCLICommandRunner(),
         sockets: any LoopbackSocketOpening = LiveLoopbackSockets(),
         startServer: @escaping ScrcpyServerStarter = { try AdbShellServer(adb: $0, arguments: $1) },
         checkServerFile: @escaping @Sendable (URL) throws -> Void = { try ScrcpySession.verify(serverFile: $0) }) {
        self.adb = adb
        self.serial = serial
        self.serverFile = serverFile
        self.video = video
        self.runner = runner
        self.sockets = sockets
        startServerProcess = startServer
        self.checkServerFile = checkServerFile
    }

    static func verify(serverFile: URL) throws {
        let data = try Data(contentsOf: serverFile)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard data.count == ScrcpyServer.byteCount, digest == ScrcpyServer.sha256 else {
            throw ScrcpyProtocolError("The scrcpy server is not version \(ScrcpyServer.version)")
        }
    }

    func start(video: @escaping @Sendable (ScrcpyVideoEvent) -> Void,
               deviceMessage: @escaping @Sendable (ScrcpyDeviceMessage) -> Void = { _ in },
               ended: @escaping @Sendable (String?) -> Void = { _ in }) async throws {
        try checkServerFile(serverFile)
        endHandler = ended
        do {
            try await adbCommand(["push", serverFile.nativePath, ScrcpyServer.devicePath(scid: scid)], timeout: .seconds(60))
            let forward = try await adbCommand(["forward", "tcp:0", "localabstract:" + ScrcpyServer.socketName(scid: scid)],
                                               timeout: .seconds(15))
            guard let port = Int(forward.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                throw ScrcpyProtocolError("adb did not name a forwarded port")
            }
            tunnelPort = port
            server = try startServerProcess(adb, ["-s", serial] + ScrcpyServer.shellArguments(scid: scid, video: self.video))
            let videoSocket = try await connectFirstSocket(port: port)
            self.videoSocket = videoSocket
            controlSocket = try await sockets.open(port: port)
            var reader = ScrcpyVideoStreamReader()
            var head = Data()
            while head.count < ScrcpyServer.deviceNameLength {
                let bytes = try await videoSocket.read()
                guard !bytes.isEmpty else { throw ScrcpyProtocolError("The server closed the stream: \(serverOutput)") }
                head.append(bytes)
            }
            deviceName = String(decoding: head.prefix(ScrcpyServer.deviceNameLength).prefix { $0 != 0 }, as: UTF8.self)
            let first = try reader.read(Data(head.dropFirst(ScrcpyServer.deviceNameLength)))
            await removeTunnel()
            first.forEach { handle($0, video) }
            readers = [
                Task { [weak self] in await self?.readVideo(from: videoSocket, reader: reader, to: video) },
                Task { [weak self] in await self?.readControl(deviceMessage) }
            ]
        } catch {
            await stop()
            throw error
        }
    }

    func send(_ message: ScrcpyControlMessage) async throws {
        guard let controlSocket, !ended else { throw ScrcpyProtocolError("The session has ended") }
        try await controlSocket.write(message.encoded)
    }

    func stop() async {
        endHandler = nil
        await finish()
    }

    private func handle(_ event: ScrcpyVideoEvent, _ video: @Sendable (ScrcpyVideoEvent) -> Void) {
        if case let .session(width, height) = event { frameSize = (width, height) }
        video(event)
    }

    private func readVideo(from socket: any LoopbackSocket, reader: ScrcpyVideoStreamReader,
                           to video: @escaping @Sendable (ScrcpyVideoEvent) -> Void) async {
        var reader = reader
        do {
            while !ended {
                let bytes = try await socket.read()
                guard !bytes.isEmpty else { return await end(nil) }
                for event in try reader.read(bytes) { handle(event, video) }
            }
        } catch {
            await end(String(describing: error))
        }
    }

    private func readControl(_ deviceMessage: @escaping @Sendable (ScrcpyDeviceMessage) -> Void) async {
        guard let socket = controlSocket else { return }
        var buffer = Data()
        do {
            while !ended {
                let bytes = try await socket.read()
                guard !bytes.isEmpty else { return await end(nil) }
                buffer.append(bytes)
                while let (message, length) = try ScrcpyDeviceMessage.parse(buffer) {
                    buffer = Data(buffer.dropFirst(length))
                    deviceMessage(message)
                }
            }
        } catch {
            await end(String(describing: error))
        }
    }

    private func end(_ problem: String?) async {
        guard !ended else { return }
        let handler = endHandler
        endHandler = nil
        await finish()
        handler?(problem)
    }

    private func finish() async {
        ended = true
        readers.forEach { $0.cancel() }
        readers = []
        videoSocket?.close()
        controlSocket?.close()
        videoSocket = nil
        controlSocket = nil
        if let server, server.isRunning { server.terminate() }
        server = nil
        await removeTunnel()
    }

    private func removeTunnel() async {
        guard let port = tunnelPort else { return }
        tunnelPort = nil
        _ = try? await adbCommand(["forward", "--remove", "tcp:\(port)"], timeout: .seconds(10))
    }

    private func connectFirstSocket(port: Int) async throws -> any LoopbackSocket {
        for _ in 0..<100 {
            if let server, !server.isRunning {
                throw ScrcpyProtocolError("The server ended: \(serverOutput)")
            }
            if let socket = try? await sockets.open(port: port) {
                let timer = Task {
                    try await Task.sleep(for: .seconds(2))
                    socket.close()
                }
                let byte = try? await socket.read()
                timer.cancel()
                if let byte, !byte.isEmpty {
                    if byte.count > 1 { return PrefixedLoopbackSocket(socket, prefix: byte.dropFirst()) }
                    return socket
                }
                socket.close()
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw ScrcpyProtocolError("The server did not answer: \(serverOutput)")
    }

    @discardableResult
    private func adbCommand(_ arguments: [String], timeout: Duration) async throws -> String {
        let result = await runner.run(CLICommand(executable: adb, arguments: ["-s", serial] + arguments, timeout: timeout))
        guard result.succeeded else { throw ScrcpyProtocolError(result.failureSummary) }
        return result.stdout
    }

    private var serverOutput: String { server?.output ?? "" }
}

final class AdbShellServer: ScrcpyServerProcess, @unchecked Sendable {
    private let process = Process()
    private var exit: ProcessExit?
    private let lock = NSLock()
    private var kept = Data()

    init(adb: URL, arguments: [String]) throws {
        let output = Pipe.childOutput()
        process.executableURL = adb
        process.arguments = arguments
        process.standardInput = FileHandle.childNullDevice()
        process.standardOutput = output
        process.standardError = output
        process.environment = RuntimeProcessEnvironment.values(executableURL: adb)
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let bytes = handle.availableData
            guard !bytes.isEmpty else { return handle.readabilityHandler = nil }
            self?.keep(bytes)
        }
        exit = try ProcessExit(running: process)
    }

    private func keep(_ bytes: Data) {
        lock.withLock {
            kept.append(bytes)
            if kept.count > 4096 { kept = Data(kept.suffix(4096)) }
        }
    }

    var isRunning: Bool { exit?.hasEnded == false }
    var output: String {
        lock.withLock { String(decoding: kept, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    func terminate() { NativeProcessTree.terminate(process: process) }
}

private final class PrefixedLoopbackSocket: LoopbackSocket, @unchecked Sendable {
    private let socket: any LoopbackSocket
    private let lock = NSLock()
    private var prefix: Data?

    init(_ socket: any LoopbackSocket, prefix: Data) {
        self.socket = socket
        self.prefix = Data(prefix)
    }

    func read() async throws -> Data {
        if let prefix = lock.withLock({ () -> Data? in defer { self.prefix = nil }; return self.prefix }) { return prefix }
        return try await socket.read()
    }

    func write(_ data: Data) async throws { try await socket.write(data) }
    func close() { socket.close() }
}
