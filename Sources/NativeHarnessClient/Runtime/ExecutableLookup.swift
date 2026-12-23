import Foundation

struct ExecutableLookup: Equatable, Sendable {
    let isWindows: Bool
    let extensions: [String]

    static let posix = ExecutableLookup(isWindows: false, extensions: [])

    static func windows(pathExtensions: String? = nil) -> ExecutableLookup {
        let listed = (pathExtensions ?? "").split(separator: ";")
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        let ordered = listed.filter { programExtensions.contains($0) } + listed.filter { batchExtensions.contains($0) }
        var seen = Set<String>()
        let extensions = ordered.filter { seen.insert($0).inserted }
        return ExecutableLookup(isWindows: true, extensions: extensions.isEmpty ? [".com", ".exe", ".bat", ".cmd"] : extensions)
    }

    static let current: ExecutableLookup = {
        #if os(Windows)
        return .windows(pathExtensions: ExecutableLookup.windows().value(of: "PATHEXT", in: ProcessInfo.processInfo.environment))
        #else
        return .posix
        #endif
    }()

    private static let programExtensions: Set<String> = [".exe", ".com"]
    private static let batchExtensions: Set<String> = [".cmd", ".bat"]

    var programsOnly: ExecutableLookup {
        ExecutableLookup(isWindows: isWindows, extensions: extensions.filter { Self.programExtensions.contains($0) })
    }

    var separator: String { isWindows ? ";" : ":" }

    var pathName: String { isWindows ? "Path" : "PATH" }

    func value(of name: String, in environment: [String: String]) -> String? {
        guard isWindows else { return environment[name] }
        let upper = name.uppercased()
        return environment.filter { $0.key.uppercased() == upper }.min { $0.key < $1.key }?.value
    }

    func searchPath(in environment: [String: String]) -> String {
        value(of: "PATH", in: environment) ?? ""
    }

    func homePath(in environment: [String: String]) -> String? {
        value(of: isWindows ? "USERPROFILE" : "HOME", in: environment).flatMap { $0.isEmpty ? nil : $0 }
    }

    func folders(in path: String) -> [String] {
        path.split(separator: isWindows ? ";" : ":").map(String.init)
    }

    func set(_ name: String, to value: String, in environment: inout [String: String]) {
        guard isWindows else {
            environment[name] = value
            return
        }
        let upper = name.uppercased()
        for key in environment.keys.filter({ $0.uppercased() == upper }) {
            environment[key] = nil
        }
        environment[upper == "PATH" ? pathName : name] = value
    }

    func normalized(_ environment: [String: String]) -> [String: String] {
        guard isWindows else { return environment }
        var result: [String: String] = [:]
        var seen = Set<String>()
        for key in environment.keys.sorted() where seen.insert(key.uppercased()).inserted {
            result[key.uppercased() == "PATH" ? pathName : key] = environment[key]
        }
        return result
    }

    func nativePath(_ url: URL) -> String {
        (isWindows ? PathRules.windows : PathRules.posix).nativePath(of: url)
    }

    func program(at url: URL, fileManager: FileManager = .default) -> URL? {
        guard isWindows else {
            return fileManager.isExecutableFile(atPath: url.path(percentEncoded: false)) ? url : nil
        }
        if !url.pathExtension.isEmpty, extensions.contains("." + url.pathExtension.lowercased()) {
            return Self.isFile(url, fileManager) ? url : nil
        }
        let folder = url.deletingLastPathComponent()
        let name = url.lastPathComponent
        return extensions.lazy.map { folder.appending(path: name + $0) }.first { Self.isFile($0, fileManager) }
    }

    func isProgram(_ url: URL, fileManager: FileManager = .default) -> Bool {
        program(at: url, fileManager: fileManager) != nil
    }

    func find(_ name: String, inSearchPath path: String, fileManager: FileManager = .default) -> URL? {
        folders(in: path).lazy
            .compactMap { program(at: URL(filePath: $0).appending(path: name), fileManager: fileManager) }
            .first
    }

    func programName(of command: String) -> String {
        guard isWindows else { return URL(filePath: command).lastPathComponent }
        let name = command.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last.map(String.init) ?? command
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return name }
        let ending = name[dot...].lowercased()
        return Self.programExtensions.contains(ending) || Self.batchExtensions.contains(ending) ? String(name[..<dot]) : name
    }

    func withoutCommandPrompt(_ command: String, _ arguments: [String]) -> (command: String, arguments: [String]) {
        guard isWindows, programName(of: command).lowercased() == "cmd" else { return (command, arguments) }
        let options = arguments.prefix { ["/d", "/s", "/q", "/c"].contains($0.lowercased()) }
        let rest = Array(arguments.dropFirst(options.count))
        guard options.last?.lowercased() == "/c", let program = rest.first, !program.isEmpty,
              PathRules.windows.isAbsolute(program) || !program.contains(where: \.isWhitespace),
              !rest.contains(where: { $0.contains { "%!\"^&|<>()".contains($0) } }) else { return (command, arguments) }
        return (program, Array(rest.dropFirst()))
    }

    func isBatchFile(_ url: URL) -> Bool {
        isWindows && Self.batchExtensions.contains("." + url.pathExtension.lowercased())
    }

    private static func isFile(_ url: URL, _ fileManager: FileManager) -> Bool {
        var isDirectory: ObjCBool = false
        return fileManager.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDirectory)
            && !isDirectory.boolValue
    }
}
