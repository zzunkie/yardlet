import Foundation

enum GitExecutableLocator {
    static let standardPaths = [
        "/opt/homebrew/bin/git",
        "/usr/local/bin/git",
        "/opt/local/bin/git"
    ]

    static let windowsInstallPaths = [
        ("ProgramFiles", "Git\\cmd\\git.exe"),
        ("ProgramFiles(x86)", "Git\\cmd\\git.exe"),
        ("LOCALAPPDATA", "Programs\\Git\\cmd\\git.exe"),
        ("USERPROFILE", "scoop\\apps\\git\\current\\cmd\\git.exe")
    ] + ["18", "2022"].flatMap { release in
        ["Community", "Professional", "Enterprise"].map { edition in
            ("ProgramFiles", "Microsoft Visual Studio\\\(release)\\\(edition)\\Common7\\IDE\\CommonExtensions\\Microsoft\\TeamFoundation\\"
                + "Team Explorer\\Git\\cmd\\git.exe")
        }
    }

    static func preferredURL(
        candidates: [String] = defaultCandidates(),
        isExecutableFile: (String) -> Bool = isExecutableFile
    ) -> URL {
        URL(filePath: candidates.first(where: isExecutableFile) ?? fallbackPath)
    }

    static func current(_ url: URL, preferred: () -> URL = { preferredURL() }) -> URL {
        isMissing(url) ? preferred() : url
    }

    static func isMissing(_ url: URL) -> Bool {
        !isExecutableFile(ExecutableLookup.current.nativePath(url))
    }

    static func defaultCandidates() -> [String] {
        #if os(Windows)
        return windowsCandidates(environment: RuntimeProcessEnvironment.app)
        #else
        return standardPaths
        #endif
    }

    static func windowsCandidates(environment: [String: String], lookup: ExecutableLookup = .windows()) -> [String] {
        windowsCandidates(named: "git.exe", installPaths: windowsInstallPaths, environment: environment, lookup: lookup)
    }

    static func windowsCandidates(named name: String, installPaths: [(String, String)], environment: [String: String],
                                  lookup: ExecutableLookup = .windows()) -> [String] {
        let rules = PathRules.windows
        let inPath = lookup.folders(in: lookup.searchPath(in: environment))
            .filter(rules.isAbsolute)
            .map { join($0, name) }
        let installed = installPaths.compactMap { name, rest in
            lookup.value(of: name, in: environment).flatMap { rules.isAbsolute($0) ? join($0, rest) : nil }
        }
        var seen = Set<String>()
        return (inPath + installed).filter { seen.insert($0.lowercased()).inserted }
    }

    private static var fallbackPath: String {
        #if os(Windows)
        return "C:\\Program Files\\Git\\cmd\\git.exe"
        #else
        return "/usr/bin/git"
        #endif
    }

    static let quietVariables: [String: String] = {
        var quiet = [
            "GIT_OPTIONAL_LOCKS": "0", "GIT_TERMINAL_PROMPT": "0", "GIT_ASKPASS": "", "SSH_ASKPASS_REQUIRE": "never",
            "GCM_INTERACTIVE": "never"
        ]
        #if os(Windows)
        quiet["SSH_ASKPASS_REQUIRE"] = "force"
        quiet["SSH_ASKPASS"] = "yardlet-asks-nothing"
        #endif
        return quiet
    }()

    static func environment(for executableURL: URL, overrides: [String: String] = [:]) -> [String: String] {
        withOwnSettings(RuntimeProcessEnvironment.values(executableURL: executableURL,
                                                         overrides: quietVariables.merging(overrides) { $1 }))
    }

    static func withOwnSettings(_ environment: [String: String]) -> [String: String] {
        var environment = environment
        let count = max(0, environment["GIT_CONFIG_COUNT"].flatMap(Int.init) ?? 0)
        environment["GIT_CONFIG_KEY_\(count)"] = "core.fsmonitor"
        environment["GIT_CONFIG_VALUE_\(count)"] = "false"
        environment["GIT_CONFIG_COUNT"] = String(count + 1)
        #if os(Windows)
        environment["GIT_CONFIG_KEY_\(count + 1)"] = "core.longpaths"
        environment["GIT_CONFIG_VALUE_\(count + 1)"] = "true"
        environment["GIT_CONFIG_COUNT"] = String(count + 2)
        #endif
        return environment
    }

    private static func join(_ folder: String, _ name: String) -> String {
        folder.hasSuffix("\\") || folder.hasSuffix("/") ? folder + name : folder + "\\" + name
    }

    static func isExecutableFile(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            return false
        }
        #if os(Windows)
        return true
        #else
        return FileManager.default.isExecutableFile(atPath: path)
        #endif
    }
}
