import Foundation

enum RuntimeProcessEnvironment {
    static var app: [String: String] {
        let base = ProcessInfo.processInfo.environment
        #if os(Windows)
        return withFoldersAddedSinceLaunch(SystemSearchPath.folders, base: base, lookup: .current)
        #else
        return withLoginShellPath(LoginShellPath.value, base: base)
        #endif
    }

    static func withFoldersAddedSinceLaunch(_ folders: [String], base: [String: String],
                                            lookup: ExecutableLookup) -> [String: String] {
        let current = lookup.folders(in: lookup.searchPath(in: base))
        var seen = Set(current.map { normalizedPath($0, lookup: lookup).lowercased() })
        let added = folders.filter { !$0.isEmpty && seen.insert(normalizedPath($0, lookup: lookup).lowercased()).inserted }
        guard !added.isEmpty else { return base }
        var values = base
        lookup.set("PATH", to: (current + added).joined(separator: lookup.separator), in: &values)
        return values
    }

    static func withLoginShellPath(_ loginPath: String?, base: [String: String]) -> [String: String] {
        guard let loginPath else { return base }
        var values = base
        var seen = Set<String>()
        values["PATH"] = (loginPath.split(separator: ":") + (base["PATH"] ?? "").split(separator: ":"))
            .filter { seen.insert(String($0)).inserted }
            .joined(separator: ":")
        return values
    }

    static func accountCommand(for harness: HarnessKind, connection: ProviderConnection?) -> [String: String] {
        var values = connection?.environment ?? [:]
        switch harness {
        case .claudeCode: values["DISABLE_AUTOUPDATER"] = "1"
        case .museCode: values["MUSE_NO_AUTO_UPDATE"] = "1"
        case .antigravityCLI: values["AGY_CLI_DISABLE_AUTO_UPDATE"] = "true"
        default: break
        }
        return values
    }

    static func values(
        executableURL: URL,
        base: [String: String] = app,
        overrides: [String: String] = [:],
        lookup: ExecutableLookup = .current
    ) -> [String: String] {
        var values = lookup.normalized(base)
        let preferredPaths = lookup.isWindows
            ? windowsPreferredPaths(executableURL: executableURL, base: base, lookup: lookup)
            : posixPreferredPaths(executableURL: executableURL, base: base)
        let existingPaths = lookup.folders(in: lookup.searchPath(in: base))
            .map { normalizedPath($0, lookup: lookup) }
        var seen = Set<String>()
        lookup.set("PATH", to: (preferredPaths + existingPaths)
            .filter { !$0.isEmpty && seen.insert(lookup.isWindows ? $0.lowercased() : $0).inserted }
            .joined(separator: lookup.separator), in: &values)
        if CLIRuntimeOverrides.isYardletCopy(executableURL) {
            lookup.set("AGY_CLI_DISABLE_AUTO_UPDATE", to: "true", in: &values)
            lookup.set("DISABLE_AUTOUPDATER", to: "1", in: &values)
        }
        for (name, value) in overrides {
            lookup.set(name, to: value, in: &values)
        }
        return forProgram(values, lookup: lookup)
    }

    private static func posixPreferredPaths(executableURL: URL, base: [String: String]) -> [String] {
        let home = base["HOME"].flatMap { $0.isEmpty ? nil : $0 }
            ?? FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
        return [
            executableURL.deletingLastPathComponent().path(percentEncoded: false),
            URL(filePath: home).appending(path: ".local/bin").path(percentEncoded: false),
            URL(filePath: home).appending(path: ".bun/bin").path(percentEncoded: false),
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin",
            "/bin",
            "/usr/sbin",
            "/sbin"
        ].map { normalizedPath($0) }
    }

    private static func windowsPreferredPaths(executableURL: URL, base: [String: String],
                                              lookup: ExecutableLookup) -> [String] {
        let home = normalizedPath(lookup.homePath(in: base)
            ?? lookup.nativePath(FileManager.default.homeDirectoryForCurrentUser), lookup: lookup)
        var paths = [lookup.nativePath(executableURL.deletingLastPathComponent()), home + "\\.local\\bin", home + "\\.bun\\bin"]
        if let appData = lookup.value(of: "APPDATA", in: base), !appData.isEmpty {
            paths.append(normalizedPath(appData, lookup: lookup) + "\\npm")
        }
        return paths.map { normalizedPath($0, lookup: lookup) }
    }

    static func searchDirectories(home: URL,
                                  path: String = ExecutableLookup.current.searchPath(in: RuntimeProcessEnvironment.app),
                                  fileManager: FileManager = .default, lookup: ExecutableLookup = .current) -> [URL] {
        if lookup.isWindows {
            return windowsSearchDirectories(home: home, path: path, environment: ProcessInfo.processInfo.environment,
                                            lookup: lookup)
        }
        var directories = [".local/bin", ".bun/bin", ".volta/bin", ".cargo/bin", ".deno/bin", ".npm-global/bin",
                           "Library/pnpm", ".asdf/shims", ".local/share/mise/shims", ".claude/local"]
            .map { home.appending(path: $0) }
        directories += ["/opt/homebrew/bin", "/usr/local/bin"].map { URL(filePath: $0) }
        let nvm = home.appending(path: ".nvm/versions/node", directoryHint: .isDirectory)
        let versions = ((try? fileManager.contentsOfDirectory(atPath: nvm.path(percentEncoded: false))) ?? [])
            .filter { $0.hasPrefix("v") }
            .sorted { $0.compare($1, options: .numeric) == .orderedDescending }
        directories += versions.map { nvm.appending(path: "\($0)/bin") }
        directories.append(URL(filePath: "/Applications/Docker.app/Contents/Resources/bin"))
        directories += path.split(separator: ":").map { URL(filePath: String($0)) }
        directories += ["/usr/bin", "/bin", "/usr/sbin", "/sbin"].map { URL(filePath: $0) }
        var seen = Set<String>()
        return directories.filter { seen.insert($0.standardizedFileURL.path(percentEncoded: false)).inserted }
    }

    private static func windowsSearchDirectories(home: URL, path: String, environment: [String: String],
                                                 lookup: ExecutableLookup) -> [URL] {
        var directories = [".local/bin", ".bun/bin"].map { home.appending(path: $0) }
        if let appData = lookup.value(of: "APPDATA", in: environment), !appData.isEmpty {
            directories.append(URL(filePath: appData).appending(path: "npm"))
        }
        if let localAppData = lookup.value(of: "LOCALAPPDATA", in: environment), !localAppData.isEmpty {
            directories.append(URL(filePath: localAppData).appending(path: "pnpm"))
        }
        directories += [".cargo/bin", ".deno/bin", "scoop/shims"].map { home.appending(path: $0) }
        directories += lookup.folders(in: path).map { URL(filePath: $0) }
        var seen = Set<String>()
        return directories.filter { seen.insert($0.standardizedFileURL.path(percentEncoded: false).lowercased()).inserted }
    }

    static func forProgram(_ environment: [String: String], lookup: ExecutableLookup = .current) -> [String: String] {
        withOwnDefaults(accountScoped(environment, lookup: lookup), lookup: lookup)
    }

    static func withOwnDefaults(_ environment: [String: String], lookup: ExecutableLookup = .current) -> [String: String] {
        withLongPathsInGit(withPythonInUTF8(environment, lookup: lookup), lookup: lookup)
    }

    private static func withLongPathsInGit(_ environment: [String: String], lookup: ExecutableLookup) -> [String: String] {
        let name = "GIT_CONFIG_PARAMETERS", given = lookup.value(of: name, in: environment) ?? ""
        guard lookup.isWindows, !given.lowercased().contains("core.longpaths"), !environment.contains(where: {
            $0.key.uppercased().hasPrefix("GIT_CONFIG_KEY_") && $0.value.lowercased() == "core.longpaths"
        }) else { return environment }
        var values = environment
        lookup.set(name, to: (given.isEmpty ? "" : given + " ") + "'core.longpaths=true'", in: &values)
        return values
    }

    private static func withPythonInUTF8(_ environment: [String: String], lookup: ExecutableLookup = .current) -> [String: String] {
        guard lookup.isWindows, lookup.value(of: "PYTHONIOENCODING", in: environment) == nil,
              lookup.value(of: "PYTHONUTF8", in: environment) == nil else { return environment }
        var values = environment
        lookup.set("PYTHONIOENCODING", to: "utf-8", in: &values)
        return values
    }

    static func accountScoped(_ environment: [String: String], lookup: ExecutableLookup = .current) -> [String: String] {
        guard lookup.value(of: "YARDLET_ACCOUNT_ENVIRONMENT", in: environment) == "isolated" else { return environment }
        let removed: Set<String> = [
            "OPENAI_API_KEY", "ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "CLAUDE_CODE_OAUTH_TOKEN",
            "OPENAI_CODEX_OAUTH_TOKEN", "OPENROUTER_API_KEY", "GEMINI_API_KEY", "GOOGLE_API_KEY",
            "XAI_API_KEY", "AZURE_OPENAI_API_KEY", "OPENAI_BASE_URL", "OPENAI_API_BASE",
            "ANTHROPIC_BASE_URL", "CLAUDE_CODE_USE_BEDROCK", "CLAUDE_CODE_USE_VERTEX", "CLAUDE_CODE_USE_FOUNDRY",
            "OPENCODE_CONFIG", "OPENCODE_CONFIG_DIR", "OPENCODE_CONFIG_CONTENT"
        ]
        return environment.filter { !removed.contains(lookup.isWindows ? $0.key.uppercased() : $0.key) }
    }

    private static func normalizedPath(_ path: String, lookup: ExecutableLookup = .posix) -> String {
        guard lookup.isWindows else {
            guard path.count > 1, path.hasSuffix("/") else { return path }
            return String(path.dropLast())
        }
        var trimmed = Substring(path)
        while trimmed.count > 1, trimmed.last == "\\" || trimmed.last == "/",
              !(trimmed.count == 3 && trimmed.dropFirst().first == ":") {
            trimmed = trimmed.dropLast()
        }
        return String(trimmed)
    }
}
