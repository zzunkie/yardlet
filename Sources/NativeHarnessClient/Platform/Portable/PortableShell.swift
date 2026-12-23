import Foundation

extension ShellLaunchEnvironment {
    static func userLoginShell(environment: [String: String] = ProcessInfo.processInfo.environment) -> ShellLaunchEnvironment {
        ShellLaunchEnvironment(executable: loginShellPath(environment: environment), arguments: ["-l"])
    }

    static func loginShellPath(environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        if let path = environment["SHELL"], FileManager.default.isExecutableFile(atPath: path) { return path }
        return "/bin/sh"
    }
}
