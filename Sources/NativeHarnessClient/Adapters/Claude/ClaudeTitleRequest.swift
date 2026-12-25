import Foundation

enum ClaudeTitleRequest {
    static let thinkingBudget = "MAX_THINKING_TOKENS"

    static func arguments(model: String) -> [String] {
        ["-p", "--model", model, "--system-prompt", RecentConversationTitle.systemPrompt,
         "--tools", "", "--strict-mcp-config", "--safe-mode", "--disable-slash-commands",
         "--no-session-persistence", "--output-format", "json"]
    }

    static func run(executableURL: URL, environment: [String: String], model: String, prompt: String,
                    timeout: Duration = RecentConversationTitle.timeout, exitGrace: Duration = .seconds(20)) async throws -> String {
        let worker = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let folder = try RecentConversationTitle.makeFolder()
            defer { try? FileManager.default.removeItem(at: folder) }

            let process = Process()
            let input = Pipe.childInput()
            let output = Pipe.childOutput()
            let errors = Pipe.childOutput()
            process.executableURL = executableURL
            process.arguments = arguments(model: model)
            process.currentDirectoryURL = folder
            process.standardInput = input
            process.standardOutput = output
            process.standardError = errors
            process.environment = ClaudeProcessTransport.environment(
                base: RuntimeProcessEnvironment.values(executableURL: executableURL),
                overrides: environment.merging([thinkingBudget: "0"]) { _, new in new })
            let exit = try ProcessExit(running: process, asAgent: true)

            let timeoutTask = Task {
                try? await Task.sleep(for: timeout)
                guard process.isRunning else { return false }
                if !(await exit.wait(timeout: exitGrace)), process.isRunning {
                    NativeProcessTree.terminate(process: process)
                }
                return true
            }
            return try await withTaskCancellationHandler {
                try? input.fileHandleForWriting.write(contentsOf: Data(prompt.utf8))
                try? input.fileHandleForWriting.close()
                let standardError = PipeOutput(reading: errors.fileHandleForReading, until: exit)
                let stdout = await PipeOutput(reading: output.fileHandleForReading, until: exit).whole()
                let ended = await exit.wait(timeout: timeout)
                timeoutTask.cancel()
                let timedOut = await timeoutTask.value
                try Task.checkCancellation()
                guard ended, !timedOut else {
                    throw HarnessAdapterError.capabilityUnavailable(
                        L10n.format("%@ did not answer in time.", HarnessKind.claudeCode.displayName))
                }
                return try title(fromOutput: stdout, exitCode: process.terminationStatus,
                                 errorOutput: await standardError.whole())
            } onCancel: {
                timeoutTask.cancel()
            }
        }
        return try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
    }

    static func title(fromOutput output: Data, exitCode: Int32, errorOutput: Data = Data()) throws -> String {
        let result = try? JSONDecoder().decode(JSONValue.self, from: output)
        let text = result?["result"]?.stringValue
        guard exitCode == 0, result?["is_error"]?.boolValue != true else {
            let message = text ?? String(decoding: errorOutput, as: UTF8.self)
                .split(whereSeparator: \.isNewline).last.map(String.init) ?? ""
            throw HarnessAdapterError.processExited(code: exitCode, message: message)
        }
        let line = text?.split(whereSeparator: \.isNewline).first.map(String.init)
        guard let title = SessionTitleProjection.normalizedProviderTitle(line) else {
            throw HarnessAdapterError.capabilityUnavailable(
                L10n.format("%@ did not suggest a name.", HarnessKind.claudeCode.displayName))
        }
        return title
    }
}
