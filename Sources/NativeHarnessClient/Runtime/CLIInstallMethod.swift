import Foundation

enum CLIInstallMethod: Equatable, Sendable {
    case homebrewFormula(name: String, brew: URL)
    case homebrewCask(token: String, brew: URL, versionDirectory: URL)
    case npmGlobal(package: String, npm: URL, packageDirectory: URL)
    case selfUpdater(CLISelfUpdater)
    case appBundled(appName: String)
    case manual

    var canUpdate: Bool {
        switch self {
        case .homebrewFormula, .homebrewCask, .npmGlobal, .selfUpdater: true
        case .appBundled, .manual: false
        }
    }

    var displayText: String {
        switch self {
        case let .homebrewFormula(name, _): L10n.format("Homebrew formula %@", name)
        case let .homebrewCask(token, _, _): L10n.format("Homebrew cask %@", token)
        case let .npmGlobal(package, _, _): L10n.format("npm global package %@", package)
        case let .selfUpdater(updater): L10n.format("Updates itself (%@)", updater.commandText)
        case let .appBundled(app): L10n.format("Comes with the %@ app", app)
        case .manual: L10n.string("Installed by hand")
        }
    }
}

struct CLISelfUpdater: Equatable, Sendable {
    enum Kind: String, Sendable {
        case antigravity, claudeNative, cursor, grok, openCode, hermes
    }

    let kind: Kind
    let updateArguments: [String]
    let checkArguments: [String]?
    let retention: CLIPreviousVersionRetention

    var commandText: String {
        let name = switch kind {
        case .antigravity: "agy"
        case .claudeNative: "claude"
        case .cursor: "cursor-agent"
        case .grok: "grok"
        case .openCode: "opencode"
        case .hermes: "hermes"
        }
        return ([name] + updateArguments).joined(separator: " ")
    }
}

enum CLIPreviousVersionRetention: Equatable, Sendable {
    case installerKeepsEarlierVersions
    case yardletCopy(root: URL, executable: URL)
    case yardletCopyOfShim(shim: URL, package: URL)
    case none
}

enum CLIInstallDetector {
    static func detect(
        harness: HarnessKind,
        executable: URL,
        fileManager: FileManager = .default,
        lookup: ExecutableLookup = .current,
        searchPath: @autoclosure () -> String = ExecutableLookup.current.searchPath(in: RuntimeProcessEnvironment.app)
    ) -> CLIInstallMethod {
        let resolved = executable.standardizedFileURL.resolvingSymlinksInPath()
        let components = resolved.pathComponents
        if lookup.isWindows {
            return windowsNpmPackage(shim: executable.standardizedFileURL, fileManager: fileManager, lookup: lookup,
                                     searchPath: searchPath())
                ?? selfUpdater(harness: harness, resolved: resolved, components: components, lookup: lookup)
                    .map(CLIInstallMethod.selfUpdater) ?? .manual
        }
        func url(_ parts: ArraySlice<String>) -> URL {
            URL(filePath: NSString.path(withComponents: Array(parts)))
        }
        func executableFile(_ url: URL) -> URL? {
            fileManager.isExecutableFile(atPath: url.path(percentEncoded: false)) ? url : nil
        }

        if let index = components.lastIndex(of: "claude-code"), index > 0, components[index - 1] == "Claude" {
            return .appBundled(appName: "Claude")
        }
        if let app = components.firstIndex(where: { $0.hasSuffix(".app") }),
           components.indices.contains(app + 1), components[app + 1] == "Contents" {
            return .appBundled(appName: String(components[app].dropLast(4)))
        }
        if let index = components.lastIndex(of: "Caskroom"), index > 0, components.count > index + 3,
           let brew = executableFile(url(components[..<index]).appending(path: "bin/brew")) {
            return .homebrewCask(token: components[index + 1], brew: brew,
                versionDirectory: url(components[...(index + 2)]))
        }
        if let index = components.lastIndex(of: "Cellar"), index > 0, components.count > index + 3,
           let brew = executableFile(url(components[..<index]).appending(path: "bin/brew")) {
            return .homebrewFormula(name: components[index + 1], brew: brew)
        }
        if let index = components.firstIndex(of: "node_modules"), index > 1, components[index - 1] == "lib",
           components.count > index + 1 {
            let scoped = components[index + 1].hasPrefix("@")
            let end = scoped ? index + 2 : index + 1
            if components.count > end,
               let npm = executableFile(url(components[..<(index - 1)]).appending(path: "bin/npm")) {
                let package = components[(index + 1)...end].joined(separator: "/")
                return .npmGlobal(package: package, npm: npm, packageDirectory: url(components[...end]))
            }
        }
        return selfUpdater(harness: harness, resolved: resolved, components: components, lookup: lookup)
            .map(CLIInstallMethod.selfUpdater) ?? .manual
    }

    private static func windowsNpmPackage(shim: URL, fileManager: FileManager, lookup: ExecutableLookup,
                                          searchPath: String) -> CLIInstallMethod? {
        guard lookup.isBatchFile(shim), let data = fileManager.contents(atPath: shim.path(percentEncoded: false)),
              data.count <= 64 * 1024, let script = NPMCommandShim.parse(String(decoding: data, as: UTF8.self))?.script,
              script.count > 2, script[0].lowercased() == "node_modules" else { return nil }
        let name = Array(script[1...(script[1].hasPrefix("@") ? 2 : 1)])
        guard script.count > name.count + 1 else { return nil }
        let folder = shim.deletingLastPathComponent()
        guard let npm = lookup.program(at: folder.appending(path: "npm"), fileManager: fileManager)
            ?? lookup.find("npm", inSearchPath: searchPath, fileManager: fileManager) else { return nil }
        let package = name.reduce(folder.appending(path: "node_modules")) { $0.appending(path: $1) }
        return .npmGlobal(package: name.joined(separator: "/"), npm: npm, packageDirectory: package)
    }

    static func executable(_ resolved: URL, inside root: URL) -> URL {
        guard let relative = PathRules.current.relativePath(of: resolved, in: root) else { return root }
        return relative.isEmpty ? root : root.appending(path: relative)
    }

    private static func selfUpdater(harness: HarnessKind, resolved: URL, components: [String],
                                    lookup: ExecutableLookup) -> CLISelfUpdater? {
        func parent(_ offset: Int) -> String? {
            components.indices.contains(components.count - 1 - offset) ? components[components.count - 1 - offset] : nil
        }
        let copy = CLIPreviousVersionRetention.yardletCopy(root: resolved, executable: resolved)
        let program = lookup.isWindows ? resolved.deletingPathExtension().lastPathComponent.lowercased()
            : resolved.lastPathComponent
        switch harness {
        case .claudeCode where lookup.isWindows && program == "claude" && parent(1) == "bin" && parent(2) == ".local":
            return CLISelfUpdater(kind: .claudeNative, updateArguments: ["update"], checkArguments: nil, retention: copy)
        case .grokBuild where lookup.isWindows && program == "grok" && parent(1) == "bin" && parent(2) == ".grok":
            return CLISelfUpdater(kind: .grok, updateArguments: ["update"], checkArguments: ["update", "--check", "--json"],
                retention: copy)
        case .antigravityCLI where program == "agy":
            return CLISelfUpdater(kind: .antigravity, updateArguments: ["update"], checkArguments: nil,
                retention: copy)
        case .claudeCode where parent(1) == "versions" && parent(2) == "claude":
            return CLISelfUpdater(kind: .claudeNative, updateArguments: ["update"], checkArguments: nil,
                retention: .installerKeepsEarlierVersions)
        case .cursorAgent where parent(2) == "versions" && parent(3) == "cursor-agent":
            return CLISelfUpdater(kind: .cursor, updateArguments: ["update"], checkArguments: nil,
                retention: .installerKeepsEarlierVersions)
        case .grokBuild where parent(1) == "downloads" && parent(2) == ".grok":
            return CLISelfUpdater(kind: .grok, updateArguments: ["update"], checkArguments: ["update", "--check", "--json"],
                retention: .installerKeepsEarlierVersions)
        case .openCode where parent(1) == "bin" && parent(2) == ".opencode":
            return CLISelfUpdater(kind: .openCode, updateArguments: ["upgrade"], checkArguments: nil,
                retention: copy)
        case .hermes where components.contains("hermes-agent") && ["bin", "Scripts"].contains(parent(1)) && parent(2) == "venv":
            return CLISelfUpdater(kind: .hermes, updateArguments: ["update"], checkArguments: nil, retention: .none)
        default:
            return nil
        }
    }
}
