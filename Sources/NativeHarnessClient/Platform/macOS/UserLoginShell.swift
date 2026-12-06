import Darwin
import Foundation

extension ShellLaunchEnvironment {
    static func userLoginShell(environment: [String: String] = ProcessInfo.processInfo.environment) -> ShellLaunchEnvironment {
        ShellLaunchEnvironment(executable: loginShellPath(environment: environment), arguments: ["-l"])
    }

    static func loginShellPath(environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        if let entry = getpwuid(getuid()), let raw = entry.pointee.pw_shell {
            let path = String(cString: raw)
            if path.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        if let path = environment["SHELL"], path.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return "/bin/zsh"
    }
}
