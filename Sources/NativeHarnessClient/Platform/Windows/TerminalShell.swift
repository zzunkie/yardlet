import Foundation

enum TerminalShell: Equatable {
    case powerShell, commandPrompt, gitBash, linux

    init?(program path: String) {
        let names = PathRules.windows.names(path.lowercased()), name = names.last ?? ""
        switch name.hasSuffix(".exe") ? String(name.dropLast(4)) : name {
        case "powershell", "pwsh": self = .powerShell
        case "cmd": self = .commandPrompt
        case "wsl": self = .linux
        case "bash", "sh": self = names.dropLast().last == "system32" ? .linux : .gitBash
        default: return nil
        }
    }

    static func inFront(of program: String, process: Int32?, newestChild: (Int32) -> (process: Int32, program: String)?) -> Self? {
        guard var shell = Self(program: program) else { return nil }
        var current = process
        for _ in 0..<16 where shell != .linux {
            guard let child = current.flatMap(newestChild), let next = Self(program: child.program) else { break }
            (shell, current) = (next, child.process)
        }
        return shell
    }

    func words(for files: [URL]) -> String { files.map { quoted($0.nativePath) }.joined(separator: " ") }

    private func quoted(_ path: String) -> String {
        switch self {
        case .powerShell: PowerShellText.literal(path)
        case .commandPrompt: "\"\(path)\""
        case .gitBash: Self.literal(path.replacingOccurrences(of: "\\", with: "/"))
        case .linux: Self.literal(Self.linuxPath(path))
        }
    }

    private static func literal(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func linuxPath(_ path: String) -> String {
        let names = PathRules.windows.names(path)
        if let drive = names.first, drive.hasSuffix(":") {
            return (["/mnt", drive.dropLast().lowercased()] + names.dropFirst().filter { !$0.isEmpty }).joined(separator: "/")
        }
        if names.count > 3, ["wsl.localhost", "wsl$"].contains(names[2].lowercased()) {
            return "/" + names.dropFirst(4).joined(separator: "/")
        }
        return names.joined(separator: "/")
    }
}
