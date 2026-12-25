import Foundation

enum CLIProcess {
    static func run(_ command: CLICommand, currentDirectory: URL? = nil) async -> CLICommandResult {
        let result = await runForData(command, currentDirectory: currentDirectory)
        return CLICommandResult(exitCode: result.exitCode, stdout: String(decoding: result.stdout, as: UTF8.self),
                                stderr: result.stderr)
    }

    static func runForData(_ command: CLICommand, currentDirectory: URL? = nil) async
        -> (exitCode: Int32, stdout: Data, stderr: String) {
        await Task.detached(priority: .utility) {
            let process = Process()
            let output = Pipe.childOutput()
            let error = Pipe.childOutput()
            process.executableURL = command.executable
            process.arguments = command.arguments
            let input = command.standardInput.map { _ in Pipe.childInput() }
            process.standardInput = input ?? FileHandle.childNullDevice()
            process.standardOutput = output
            process.standardError = error
            if let currentDirectory { process.currentDirectoryURL = currentDirectory }
            process.environment = RuntimeProcessEnvironment.values(executableURL: command.executable,
                overrides: ["NO_COLOR": "1", "PAGER": "cat"].merging(command.environment) { _, new in new })
            let exit: ProcessExit
            do { exit = try ProcessExit(running: process, asAgent: command.asAgent) } catch {
                return (-1, Data(), error.localizedDescription)
            }
            if let input, let data = command.standardInput {
                Task.detached {
                    try? input.fileHandleForWriting.write(contentsOf: data)
                    try? input.fileHandleForWriting.close()
                }
            }
            let timeout = command.timeout
            let timer = Task {
                do { try await Task.sleep(for: timeout) } catch { return false }
                guard process.isRunning else { return false }
                NativeProcessTree.terminate(process: process)
                return true
            }
            let standardOutput = PipeOutput(reading: output.fileHandleForReading, until: exit)
            let standardError = PipeOutput(reading: error.fileHandleForReading, until: exit)
            let outputData = await standardOutput.whole()
            let stderr = await standardError.whole()
            let ended = await exit.wait(timeout: .seconds(10))
            timer.cancel()
            if await timer.value { return (-1, outputData, L10n.string("Timed out")) }
            return (ended ? process.terminationStatus : -1, outputData, String(decoding: stderr, as: UTF8.self))
        }.value
    }

    struct ExchangeStep: Sendable {
        var line: Data
        var answer: @Sendable (JSONValue) -> CLIVerification?
    }

    static func exchange(
        executable: URL,
        arguments: [String],
        environment: [String: String],
        steps: [ExchangeStep],
        timeout: Duration
    ) async -> CLIVerification {
        await Task.detached(priority: .utility) {
            let folder = FileManager.default.temporaryDirectory
                .appending(path: "Yardlet-CLICheck-\(UUID().uuidString)", directoryHint: .isDirectory)
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700])
            } catch { return .failed(error.localizedDescription) }
            defer { try? FileManager.default.removeItem(at: folder) }

            let process = Process()
            let input = Pipe.childInput()
            let output = Pipe.childOutput()
            process.executableURL = executable
            process.arguments = arguments
            process.currentDirectoryURL = folder
            process.standardInput = input
            process.standardOutput = output
            process.standardError = FileHandle.childNullDevice()
            process.environment = environment
            let exit: ProcessExit
            do { exit = try ProcessExit(running: process, asAgent: true) } catch { return .failed(error.localizedDescription) }
            let timer = Task {
                do { try await Task.sleep(for: timeout) } catch { return false }
                guard process.isRunning else { return false }
                NativeProcessTree.terminate(process: process)
                return true
            }
            defer {
                timer.cancel()
                try? input.fileHandleForWriting.close()
                if process.isRunning { NativeProcessTree.terminate(process: process) }
                _ = exit.waitBlockingThread(timeout: .seconds(5))
            }

            var chunks = output.fileHandleForReading.chunks(until: exit).makeAsyncIterator()
            var buffer = Data()
            for step in steps {
                do { try input.fileHandleForWriting.write(contentsOf: step.line) } catch {
                    return .failed(L10n.string("The CLI stopped before it answered"))
                }
                var verdict: CLIVerification?
                reading: while verdict == nil {
                    while let newline = buffer.firstIndex(of: 0x0A) {
                        let line = Data(buffer[..<newline])
                        buffer.removeSubrange(...newline)
                        guard let value = try? JSONDecoder().decode(JSONValue.self, from: line) else { continue }
                        if let answer = step.answer(value) { verdict = answer; break reading }
                    }
                    guard let chunk = await chunks.next(), buffer.count + chunk.count <= 8 * 1_048_576 else { break }
                    buffer.append(chunk)
                }
                guard let verdict else {
                    timer.cancel()
                    return await timer.value ? .failed(L10n.string("Timed out"))
                        : .failed(L10n.string("The CLI stopped before it answered"))
                }
                guard verdict == .passed else { return verdict }
            }
            return .passed
        }.value
    }
}

struct LiveCLICommandRunner: CLICommandRunning {
    func run(_ command: CLICommand) async -> CLICommandResult {
        await CLIProcess.run(command)
    }
}
