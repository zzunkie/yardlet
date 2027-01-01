import Foundation

struct RewindGitListing: Sendable {
    enum Failure: Error, Equatable {
        case notARepository
        case timedOut
        case failed
    }

    let timeout: Duration
    var executableURL: URL = GitExecutableLocator.preferredURL()

    func repositoryRoot(of folder: URL) async throws -> URL {
        let output = try await run(["rev-parse", "--show-toplevel"], in: folder)
        let path = output.trimmingCharacters(in: .newlines)
        guard !path.isEmpty else { throw Failure.notARepository }
        return URL(filePath: path, directoryHint: .isDirectory).standardizedFileURL
    }

    func files(in root: URL) async throws -> [String: Bool] {
        let output = try await run(["ls-files", "-z", "-t", "--cached", "--others", "--exclude-standard"], in: root)
        var listed: [String: Bool] = [:]
        for line in output.split(separator: "\0") where line.count > 2 {
            let path = String(line.dropFirst(2))
            guard !path.hasSuffix("/") else { continue }
            listed[path] = (listed[path] ?? false) || !line.hasPrefix("?")
        }
        return listed
    }

    private func run(_ arguments: [String], in folder: URL) async throws -> String {
        let outputURL = FileManager.default.temporaryDirectory.appending(path: "yardlet-rewind-\(UUID().uuidString).out")
        let output = try TemporaryItem.makeForOutput(outputURL)
        defer { TemporaryItem.remove(outputURL) }
        defer { try? output.close() }
        let executable = GitExecutableLocator.current(executableURL)
        let process = Process()
        process.executableURL = executable
        process.currentDirectoryURL = folder.standardizedFileURL
        let longPaths = PathRules.current.isWindows ? ["-c", "core.longpaths=true"] : []
        process.arguments = ["--no-optional-locks", "-c", "core.quotePath=false", "-c", "core.untrackedCache=false",
                             "-c", "core.fsmonitor=false"] + longPaths + arguments
        process.environment = GitExecutableLocator.environment(for: executable,
                                                               overrides: ["GIT_PAGER": "cat", "GIT_OPTIONAL_LOCKS": "0"])
        process.standardInput = FileHandle.childNullDevice()
        process.standardOutput = output
        process.standardError = FileHandle.childNullDevice()
        let exit: ProcessExit
        do { exit = try ProcessExit(running: process) } catch { throw Failure.notARepository }
        guard await exit.wait(timeout: timeout) else {
            NativeProcessTree.terminate(process: process)
            throw Failure.timedOut
        }
        guard exit.status == 0 else { throw arguments.first == "rev-parse" ? Failure.notARepository : Failure.failed }
        try output.synchronize()
        return String(decoding: try Data(contentsOf: outputURL), as: UTF8.self)
    }
}
