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
    case none
}

enum CLIInstallDetector {
    static func detect(
        harness: HarnessKind,
        executable: URL,
        fileManager: FileManager = .default
    ) -> CLIInstallMethod {
        let resolved = executable.standardizedFileURL.resolvingSymlinksInPath()
        let components = resolved.pathComponents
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
        return selfUpdater(harness: harness, resolved: resolved, components: components).map(CLIInstallMethod.selfUpdater)
            ?? .manual
    }

    static func executable(_ resolved: URL, inside root: URL) -> URL {
        guard let relative = PathRules.current.relativePath(of: resolved, in: root) else { return root }
        return relative.isEmpty ? root : root.appending(path: relative)
    }

    private static func selfUpdater(harness: HarnessKind, resolved: URL, components: [String]) -> CLISelfUpdater? {
        func parent(_ offset: Int) -> String? {
            components.indices.contains(components.count - 1 - offset) ? components[components.count - 1 - offset] : nil
        }
        switch harness {
        case .antigravityCLI where resolved.lastPathComponent == "agy":
            return CLISelfUpdater(kind: .antigravity, updateArguments: ["update"], checkArguments: nil,
                retention: .yardletCopy(root: resolved, executable: resolved))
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
                retention: .yardletCopy(root: resolved, executable: resolved))
        case .hermes where components.contains("hermes-agent") && parent(1) == "bin" && parent(2) == "venv":
            return CLISelfUpdater(kind: .hermes, updateArguments: ["update"], checkArguments: nil, retention: .none)
        default:
            return nil
        }
    }
}
