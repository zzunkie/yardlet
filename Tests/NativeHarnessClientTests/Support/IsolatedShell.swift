import Foundation
@testable import NativeHarnessClient

extension ShellLaunchEnvironment {
    static func isolatedZsh(in folder: URL) -> ShellLaunchEnvironment {
        ShellLaunchEnvironment(executable: "/bin/zsh", arguments: ["-l"], overrides: [
            "ZDOTDIR": folder.path(percentEncoded: false),
            "HISTFILE": folder.appending(path: ".zsh_history").path(percentEncoded: false)
        ])
    }
}
