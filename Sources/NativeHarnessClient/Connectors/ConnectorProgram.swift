import Foundation

struct ConnectorProgram: Codable, Equatable, Sendable {
    enum Runtime: String, Codable, Sendable {
        case npx
        case uvx
        case docker
        case command
    }

    var runtime: Runtime
    var program: String
    var package: String?
    var version: String?
    var origin: String
    var environmentNames: [String] = []

    var key: String? {
        package.map { ConnectorPrograms.key(program: program, package: $0) }
    }

    var summary: String {
        [program, [package, version].compactMap { $0 }.joined(separator: " ")].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var missingRuntimeAdvice: String {
        switch runtime {
        case .npx: ConnectorProgramWords.npxMissing
        case .uvx: ConnectorProgramWords.uvxMissing
        case .docker: ConnectorProgramWords.dockerMissing
        case .command: ConnectorProgramWords.missing(program)
        }
    }
}

struct ConnectorProgramSpec: Codable, Equatable, Sendable {
    var arguments: [String]
    var environment: [String: String]
}

struct ConnectorProgramLaunch: Equatable, Sendable {
    var executable: URL
    var arguments: [String]
    var environment: [String: String]
    var directory: URL
}

enum ConnectorPrograms {
    static func plan(_ package: MCPRegistryEntry.Package, entry: MCPRegistryEntry,
                     values: [String: String]) -> (program: ConnectorProgram, spec: ConnectorProgramSpec) {
        var environment: [String: String] = [:]
        for input in package.environment {
            if let value = values[input.name]?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                environment[input.name] = value
            }
        }
        func filled(_ argument: MCPRegistryEntry.Package.Argument) -> [String]? {
            guard let value = argument.value else { return argument.flag.map { [$0] } }
            var text = value
            for input in package.argumentInputs where text.contains("{\(input.name)}") {
                let given = values[input.name]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !given.isEmpty else { return nil }
                text = text.replacingOccurrences(of: "{\(input.name)}", with: given)
            }
            if let flag = argument.flag, ["-e", "--env"].contains(flag), package.kind == .oci,
               let equals = text.firstIndex(of: "="), MCPRegistryCheck.isEnvironmentName(String(text[..<equals])) {
                let name = String(text[..<equals])
                environment[name] = String(text[text.index(after: equals)...])
                return [flag, name]
            }
            return (argument.flag.map { [$0] } ?? []) + [text]
        }
        let runtime = package.runtimeArguments.compactMap(filled).flatMap { $0 }
        let arguments = package.packageArguments.compactMap(filled).flatMap { $0 }
        let pinned = package.version.flatMap { $0 == "latest" ? nil : $0 }
        let all: [String]
        let program: ConnectorProgram.Runtime
        switch package.kind {
        case .npm:
            program = .npx
            all = ["-y"] + runtime + [package.identifier + (pinned.map { "@\($0)" } ?? "")] + arguments
        case .pypi:
            program = .uvx
            all = runtime + [package.identifier + (pinned.map { "==\($0)" } ?? "")] + arguments
        case .oci:
            program = .docker
            let tagged = package.identifier.contains("@sha256:") || package.identifier.split(separator: "/").last?.contains(":") == true
            let image = tagged ? package.identifier : package.identifier + (pinned.map { ":\($0)" } ?? "")
            let forwarded = package.environment.map(\.name).filter { environment[$0] != nil && !runtime.contains($0) }
                .flatMap { ["-e", $0] }
            all = ["run", "-i", "--rm"] + runtime.filter { !["-i", "--interactive", "--rm"].contains($0) } + forwarded
                + [image] + arguments
        }
        let shownVersion = package.kind == .oci && pinned == nil ? nil : (pinned ?? "latest")
        return (ConnectorProgram(runtime: program, program: program.rawValue, package: package.identifier, version: shownVersion,
                                 origin: entry.name, environmentNames: environment.keys.sorted()),
                ConnectorProgramSpec(arguments: all, environment: environment))
    }

    static func key(program: String, package: String, lookup: ExecutableLookup = .current) -> String {
        var name = package.lowercased()
        if let equals = name.range(of: "==") { name = String(name[..<equals.lowerBound]) }
        if let at = name.dropFirst().lastIndex(of: "@") { name = String(name[..<at]) }
        return lookup.programName(of: program).lowercased() + "|" + name
    }

    static func commandLine(_ program: String, _ arguments: [String], hiding secrets: [String] = [],
                            lookup: ExecutableLookup = .current) -> String {
        let hidden = secrets.filter { $0.count >= 4 }
        return ([program] + arguments).map { argument in
            var shown = argument
            for secret in hidden { shown = shown.replacingOccurrences(of: secret, with: "•••") }
            return lookup.isWindows ? windowsQuoted(shown) : quoted(shown)
        }.joined(separator: " ")
    }

    private static func quoted(_ argument: String) -> String {
        guard !argument.isEmpty else { return "''" }
        let plain = argument.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || "@%+=:,./_-•".unicodeScalars.contains($0) }
        return plain ? argument : "'" + argument.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func windowsQuoted(_ argument: String) -> String {
        guard argument.isEmpty || argument.contains(where: { $0.isWhitespace || "\"&|<>^()%!".contains($0) }) else { return argument }
        return "\"" + argument.replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    static func locate(_ program: String, home: URL, fileManager: FileManager = .default,
                       lookup: ExecutableLookup = .current) -> URL? {
        let rules = lookup.isWindows ? PathRules.windows : PathRules.posix
        if rules.isAbsolute(program) { return lookup.program(at: URL(filePath: program), fileManager: fileManager) }
        let separators: Set<Character> = lookup.isWindows ? ["/", "\\"] : ["/"]
        if program.hasPrefix("~"), program.dropFirst().first.map(separators.contains) == true {
            return lookup.program(at: home.appending(path: String(program.dropFirst(2))), fileManager: fileManager)
        }
        guard !program.contains(where: separators.contains), !program.isEmpty else { return nil }
        return RuntimeProcessEnvironment.searchDirectories(home: home, fileManager: fileManager, lookup: lookup).lazy
            .compactMap { lookup.program(at: $0.appending(path: program), fileManager: fileManager) }.first
    }

    static func removeFolder(_ folder: URL, attempts: Int = 12, wait: Duration = .milliseconds(500)) async {
        let path = folder.path(percentEncoded: false)
        let mark = folder.deletingLastPathComponent()
            .appending(path: folder.lastPathComponent + "." + removedMark, directoryHint: .notDirectory)
        if FileManager.default.fileExists(atPath: path) { try? Data().write(to: mark) }
        for attempt in 0..<attempts where FileManager.default.fileExists(atPath: path) {
            if attempt > 0 { try? await Task.sleep(for: wait) }
            try? FileManager.default.removeItem(at: folder)
        }
        if !FileManager.default.fileExists(atPath: path) { try? FileManager.default.removeItem(at: mark) }
    }

    static func removeLeftFolders(in folders: URL) async {
        let files = (try? FileManager.default.contentsOfDirectory(at: folders, includingPropertiesForKeys: nil)) ?? []
        for mark in files where mark.pathExtension == removedMark {
            await removeFolder(mark.deletingPathExtension(), attempts: 1)
        }
    }

    private static let removedMark = "removed"

    static func environment(executable: URL, folder: URL, values: [String: String],
                            base: [String: String] = RuntimeProcessEnvironment.app, home: URL,
                            lookup: ExecutableLookup = .current) -> [String: String] {
        var environment = lookup.isWindows
            ? windowsEnvironment(executable: executable, base: base, home: home, lookup: lookup)
            : posixEnvironment(executable: executable, base: base, home: home)
        environment["npm_config_update_notifier"] = "false"
        for (name, place) in ["npm_config_cache": "npm", "UV_CACHE_DIR": "uv", "UV_PYTHON_INSTALL_DIR": "uv-python",
                              "UV_TOOL_DIR": "uv-tools"] {
            environment[name] = lookup.nativePath(folder.appending(path: place))
        }
        for (name, value) in values { lookup.set(name, to: value, in: &environment) }
        return environment
    }

    private static func posixEnvironment(executable: URL, base: [String: String], home: URL) -> [String: String] {
        var environment: [String: String] = ["HOME": home.path(percentEncoded: false)]
        for name in ["USER", "LOGNAME", "LANG", "LC_ALL", "LC_CTYPE", "TMPDIR", "SHELL", "TERM"] {
            if let value = base[name], !value.isEmpty { environment[name] = value }
        }
        environment["PATH"] = RuntimeProcessEnvironment.values(
            executableURL: executable, base: ["HOME": home.path(percentEncoded: false)])["PATH"] ?? "/usr/bin:/bin"
        return environment
    }

    private static let windowsNames = [
        "SystemRoot", "SystemDrive", "windir", "ComSpec", "PATHEXT", "TEMP", "TMP", "OS", "USERNAME", "USERDOMAIN",
        "USERPROFILE", "HOMEDRIVE", "HOMEPATH", "APPDATA", "LOCALAPPDATA", "ProgramData", "ALLUSERSPROFILE", "PUBLIC",
        "ProgramFiles", "ProgramFiles(x86)", "ProgramW6432", "CommonProgramFiles", "CommonProgramFiles(x86)",
        "PROCESSOR_ARCHITECTURE", "NUMBER_OF_PROCESSORS", "LANG"
    ]

    private static func windowsEnvironment(executable: URL, base: [String: String], home: URL,
                                           lookup: ExecutableLookup) -> [String: String] {
        var environment: [String: String] = [:]
        for name in windowsNames {
            if let value = lookup.value(of: name, in: base), !value.isEmpty { environment[name] = value }
        }
        if environment["USERPROFILE"] == nil { environment["USERPROFILE"] = lookup.nativePath(home) }
        var search = environment
        search[lookup.pathName] = lookup.searchPath(in: base)
        environment[lookup.pathName] = lookup.searchPath(
            in: RuntimeProcessEnvironment.values(executableURL: executable, base: search, lookup: lookup))
        return environment
    }
}

struct ConnectorProgramDraft: Identifiable, Equatable, Sendable {
    enum Source: Equatable, Sendable {
        case registry(MCPRegistryEntry, MCPRegistryEntry.Package)
        case imported(place: String, launch: NativeMCPLaunch)
    }

    var name: String
    var source: Source
    var inputs: [MCPRegistryEntry.Input]
    var initialValues: [String: String]

    var id: String {
        switch source {
        case .registry(let entry, _): "registry|\(entry.name)"
        case .imported(let place, let launch): "imported|\(place)|\(name)|\(launch.command)"
        }
    }

    static func registry(_ entry: MCPRegistryEntry, package: MCPRegistryEntry.Package) -> ConnectorProgramDraft {
        let inputs = package.argumentInputs + package.environment.filter { input in
            !package.argumentInputs.contains { $0.name == input.name }
        }
        var values: [String: String] = [:]
        for input in inputs { if let value = input.defaultValue { values[input.name] = value } }
        return ConnectorProgramDraft(name: entry.title, source: .registry(entry, package), inputs: inputs, initialValues: values)
    }

    static func imported(name: String, place: String, launch: NativeMCPLaunch) -> ConnectorProgramDraft {
        let names = (Array(launch.environment.keys) + launch.unresolved).sorted()
        let inputs = names.map { MCPRegistryEntry.Input(name: $0, summary: "", isRequired: false, isSecret: true, defaultValue: nil) }
        return ConnectorProgramDraft(name: name, source: .imported(place: place, launch: launch), inputs: inputs,
                                     initialValues: launch.environment)
    }

    var runtime: ConnectorProgram.Runtime {
        switch source {
        case .registry(_, let package):
            switch package.kind {
            case .npm: .npx
            case .pypi: .uvx
            case .oci: .docker
            }
        case .imported(_, let launch):
            ConnectorProgram.Runtime(rawValue: ExecutableLookup.current.programName(of: launch.command)) ?? .command
        }
    }

    var origin: String {
        switch source {
        case .registry(let entry, _): entry.name
        case .imported(let place, _): place
        }
    }

    var repository: URL? {
        if case .registry(let entry, _) = source { return entry.repository ?? entry.website }
        return nil
    }

    func isReady(_ values: [String: String]) -> Bool {
        inputs.filter(\.isRequired).allSatisfy { !(values[$0.name] ?? "").trimmingCharacters(in: .whitespaces).isEmpty }
    }

    func plan(_ values: [String: String]) -> (program: ConnectorProgram, spec: ConnectorProgramSpec) {
        switch source {
        case .registry(let entry, let package):
            return ConnectorPrograms.plan(package, entry: entry, values: values)
        case .imported(let place, let launch):
            var environment: [String: String] = [:]
            for input in inputs {
                if let value = values[input.name]?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                    environment[input.name] = value
                }
            }
            let package = NativeMCPConfigFiles.packageName(in: launch.arguments)
            let program = ConnectorProgram(runtime: runtime, program: launch.command, package: package, version: nil,
                                           origin: place, environmentNames: environment.keys.sorted())
            return (program, ConnectorProgramSpec(arguments: launch.arguments, environment: environment))
        }
    }

    func commandLine(_ values: [String: String]) -> String {
        let (program, spec) = plan(values)
        let secrets = inputs.filter(\.isSecret).compactMap { values[$0.name] }.filter { !$0.isEmpty }
        return ConnectorPrograms.commandLine(program.program, spec.arguments, hiding: secrets)
    }
}
