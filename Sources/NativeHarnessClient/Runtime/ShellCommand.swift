import Foundation

struct ShellCommandResult: Equatable, Sendable {
    var output: String
    var exitCode: Int32?
    var signal: Int32?
    var wasStopped = false
    var launchError: String?
}

@MainActor
protocol ShellCommandRunning: AnyObject {
    var onOutput: ((String) -> Void)? { get set }
    var onFinish: ((ShellCommandResult) -> Void)? { get set }
    func start()
    func stop()
    func terminate()
}

@MainActor
protocol TaskShell: AnyObject {
    var workingDirectory: URL { get }
    var isAlive: Bool { get }
    var wasReset: Bool { get }
    var hasOwnProcesses: Bool { get }
    var isRunningCommand: Bool { get }
    var processID: Int32 { get }
    func command(_ command: String, note: String?) -> any ShellCommandRunning
    func close()
}

extension TaskShell {
    var processID: Int32 { 0 }
}

@MainActor
final class TaskShells {
    static let limit = 16
    var launch: ShellLaunchEnvironment
    var makeShell: (URL, ShellLaunchEnvironment) -> any TaskShell
    private var shells: [UUID: any TaskShell] = [:]
    private var folders: [UUID: URL] = [:]
    private var recency: [UUID] = []

    init(launch: ShellLaunchEnvironment, makeShell: @escaping (URL, ShellLaunchEnvironment) -> any TaskShell) {
        self.launch = launch
        self.makeShell = makeShell
    }

    func shell(for taskID: UUID) -> (any TaskShell)? {
        shells[taskID]
    }

    func processIDs() -> [UUID: Int32] {
        shells.compactMapValues { $0.isAlive && $0.processID > 0 ? $0.processID : nil }
    }

    func command(_ command: String, for taskID: UUID, in folder: URL) -> any ShellCommandRunning {
        let folder = folder.standardizedFileURL
        var note: String?
        if let shell = shells[taskID] {
            let previous = folders[taskID] ?? shell.workingDirectory
            if previous != folder, shell.isAlive, shell.hasOwnProcesses {
                note = "(the session moved to \(Self.path(folder)); this shell is still in \(Self.path(previous)) "
                    + "because it has processes running \u{2014} cd when they are done)"
                folders[taskID] = folder
            } else if previous != folder {
                shell.close()
                shells[taskID] = nil
                note = "(new shell in \(Self.path(folder)) \u{2014} the session moved out of \(Self.path(previous)), "
                    + "so the environment was reset)"
            } else if !shell.isAlive {
                shells[taskID] = nil
                if shell.wasReset {
                    note = "(new shell \u{2014} the previous command was still running and was stopped, "
                        + "so the directory and environment were reset)"
                }
            }
        }
        let shell: any TaskShell
        if let existing = shells[taskID] {
            shell = existing
        } else {
            shell = makeShell(folder, launch)
            shells[taskID] = shell
            folders[taskID] = folder
        }
        recency.removeAll { $0 == taskID }
        recency.append(taskID)
        if shells.count > Self.limit,
           let oldest = recency.first(where: { $0 != taskID && shells[$0]?.isRunningCommand == false }) {
            close(oldest)
        }
        return shell.command(command, note: note)
    }

    func close(_ taskID: UUID) {
        shells.removeValue(forKey: taskID)?.close()
        folders.removeValue(forKey: taskID)
        recency.removeAll { $0 == taskID }
    }

    func closeAll() {
        for taskID in Array(shells.keys) { close(taskID) }
    }

    private static func path(_ url: URL) -> String {
        var path = url.path(percentEncoded: false)
        if path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }
}
