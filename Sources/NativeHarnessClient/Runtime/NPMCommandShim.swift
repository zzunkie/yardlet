import Foundation

enum NPMCommandShim {
    struct Target: Equatable {
        var nodeArguments: [String]
        var script: [String]
        var startsScriptItself: Bool
    }

    static func launch(
        _ executable: URL,
        arguments: [String],
        searchPath: String,
        lookup: ExecutableLookup = .current,
        fileManager: FileManager = .default
    ) throws -> (executable: URL, arguments: [String])? {
        guard lookup.isBatchFile(executable) else { return nil }
        let name = executable.lastPathComponent
        guard let data = fileManager.contents(atPath: executable.path(percentEncoded: false)), data.count <= 64 * 1024,
              let target = parse(String(decoding: data, as: UTF8.self)) else {
            throw NPMCommandShimError.notAShim(name)
        }
        let programs = lookup.programsOnly
        let folder = executable.deletingLastPathComponent()
        let script = script(of: target, in: folder)
        var isDirectory: ObjCBool = false
        guard script.pathComponents.contains(where: { $0.lowercased() == "node_modules" }) else {
            throw NPMCommandShimError.notAShim(name)
        }
        guard fileManager.fileExists(atPath: script.path(percentEncoded: false), isDirectory: &isDirectory) else {
            throw NPMCommandShimError.programGone(name)
        }
        guard !isDirectory.boolValue else { throw NPMCommandShimError.notAShim(name) }
        if target.startsScriptItself {
            guard programs.program(at: script, fileManager: fileManager) == script else {
                throw NPMCommandShimError.notAShim(name)
            }
            return (script, arguments)
        }
        guard let node = programs.program(at: folder.appending(path: "node"), fileManager: fileManager)
            ?? programs.find("node", inSearchPath: searchPath, fileManager: fileManager) else {
            throw NPMCommandShimError.nodeNotFound(name)
        }
        return (node, target.nodeArguments + [lookup.nativePath(script)] + arguments)
    }

    static func hasLostItsProgram(_ executable: URL, lookup: ExecutableLookup = .current,
                                  fileManager: FileManager = .default) -> Bool {
        guard lookup.isBatchFile(executable),
              let data = fileManager.contents(atPath: executable.path(percentEncoded: false)), data.count <= 64 * 1024,
              let target = parse(String(decoding: data, as: UTF8.self)),
              target.script.contains(where: { $0.lowercased() == "node_modules" }) else { return false }
        let script = script(of: target, in: executable.deletingLastPathComponent())
        return !fileManager.fileExists(atPath: script.path(percentEncoded: false))
    }

    static func isUnknown(_ executable: URL, searchPath: @autoclosure () -> String, lookup: ExecutableLookup = .current) -> Bool {
        guard lookup.isBatchFile(executable) else { return false }
        do {
            _ = try launch(executable, arguments: [], searchPath: searchPath(), lookup: lookup)
            return false
        } catch NPMCommandShimError.notAShim {
            return true
        } catch {
            return false
        }
    }

    private static func script(of target: Target, in folder: URL) -> URL {
        target.script.reduce(folder) { $0.appending(path: $1) }.standardizedFileURL
    }

    static func parse(_ text: String) -> Target? {
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        for line in lines where line.uppercased().hasPrefix("@SET ") {
            let name = line.dropFirst(5).prefix { $0 != "=" }.trimmingCharacters(in: .whitespaces)
            guard name.uppercased() == "PATHEXT" else { return nil }
        }
        guard let line = lines.last(where: { $0.hasSuffix("%*") }) else { return nil }
        let command = line.split(separator: "&", omittingEmptySubsequences: false).last.map(String.init) ?? line
        var tokens = Self.tokens(of: command)
        guard tokens.count >= 2, tokens.removeLast() == "%*", let script = scriptComponents(tokens.removeLast(), in: lines) else {
            return nil
        }
        guard !tokens.isEmpty else {
            return Target(nodeArguments: [], script: script, startsScriptItself: true)
        }
        let program = tokens.removeFirst()
        guard startsNode(program, in: lines), tokens.allSatisfy(isPlain) else { return nil }
        return Target(nodeArguments: tokens, script: script, startsScriptItself: false)
    }

    private static func tokens(of command: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var quoted = false
        var started = false
        for character in command {
            if character == "\"" {
                quoted.toggle()
                started = true
            } else if character.isWhitespace, !quoted {
                if started { tokens.append(current) }
                current = ""
                started = false
            } else {
                current.append(character)
                started = true
            }
        }
        if started { tokens.append(current) }
        if let first = tokens.first, first.hasPrefix("@") { tokens[0] = String(first.dropFirst()) }
        return tokens.filter { !$0.isEmpty }
    }

    private static func scriptComponents(_ word: String, in lines: [String]) -> [String]? {
        let token = npmScript(word, in: lines) ?? word
        let lowered = token.lowercased()
        guard let prefix = ["%dp0%\\", "%~dp0\\"].first(where: { lowered.hasPrefix($0) }) else { return nil }
        let relative = token.dropFirst(prefix.count)
        guard !relative.contains(where: { "%!\"^&|<>".contains($0) }) else { return nil }
        let components = relative.split(whereSeparator: { $0 == "\\" || $0 == "/" }).map(String.init)
            .filter { $0 != "." }
        return components.isEmpty ? nil : components
    }

    private static func startsNode(_ program: String, in lines: [String]) -> Bool {
        let nodeNames: Set<String> = ["node", "%dp0%\\node.exe", "%~dp0\\node.exe"]
        guard let variable = ["_prog", "node_exe"].first(where: { program.lowercased() == "%\($0)%" }) else {
            return nodeNames.contains(program.lowercased())
        }
        let assigned = values(of: variable, in: lines).map { $0.lowercased() }
        return !assigned.isEmpty && assigned.allSatisfy(nodeNames.contains)
    }

    private static func npmScript(_ word: String, in lines: [String]) -> String? {
        guard let variable = ["npm_cli_js", "npx_cli_js"].first(where: { word.lowercased() == "%\($0)%" }) else { return nil }
        let assigned = values(of: variable, in: lines)
        guard let own = assigned.first,
              assigned.dropFirst().allSatisfy({ $0.lowercased() == "%npm_prefix_\(variable)%" }) else { return nil }
        return own
    }

    private static func values(of variable: String, in lines: [String]) -> [String] {
        lines.compactMap { line in
            guard let range = line.range(of: "SET \"\(variable)=", options: .caseInsensitive) else { return nil }
            return String(line[range.upperBound...].prefix { $0 != "\"" })
        }
    }

    private static func isPlain(_ word: String) -> Bool {
        !word.isEmpty && !word.contains { "%!\"^&|<>()".contains($0) || $0.isWhitespace }
    }
}

enum NPMCommandShimError: LocalizedError, Equatable {
    case notAShim(String)
    case nodeNotFound(String)
    case programGone(String)

    var errorDescription: String? {
        switch self {
        case .notAShim(let name):
            return L10n.format("%@ is a batch file. Yardlet starts a batch file only when it is npm's launcher for a Node.js program.", name)
        case .nodeNotFound(let name):
            return L10n.format("Node.js, which %@ runs on, was not found in Path.", name)
        case .programGone(let name):
            return L10n.format("The program that %@ starts is gone. Install it again with npm.", name)
        }
    }
}
