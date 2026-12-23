import Foundation

enum ClaudeAccountHome {
    static let accountEntries: Set<String> = [
        "backups", "cache", "statsig", "telemetry", "mcp-discovery-cache", "mcp-needs-auth-cache.json"
    ]
    static let accountEntryPrefixes = ["policy-limits", "remote-settings"]
    private static let credentialWords = ["auth", "credential", "token"]

    static func isAccountEntry(_ name: String) -> Bool {
        let lowered = name.lowercased()
        return name.hasPrefix(".") || accountEntries.contains(name)
            || accountEntryPrefixes.contains { name.hasPrefix($0) }
            || credentialWords.contains { lowered.contains($0) }
    }

    struct Plan: Equatable, Sendable {
        var links: [String] = []
        var unlinkable: [String] = []
        var emptyFolders: [String] = []
        var kept: [String] = []
        var linkedElsewhere: [String] = []
        var sharesConversations = false

        var hasChanges: Bool { !links.isEmpty || !emptyFolders.isEmpty }
        var keepsOwnConversations: Bool { kept.contains("projects") }
    }

    static func plan(home: URL, primary: URL) -> Plan {
        let fileManager = FileManager.default
        let names = (try? fileManager.contentsOfDirectory(atPath: primary.path(percentEncoded: false))) ?? []
        var plan = Plan()
        let linksFiles = FileLinks.linksFiles
        for name in names.sorted() where !isAccountEntry(name) {
            let path = home.appending(path: name).path(percentEncoded: false)
            switch entry(at: path) {
            case .missing where linksFiles || isFolder(primary.appending(path: name)): plan.links.append(name)
            case .missing: plan.unlinkable.append(name)
            case .emptyFolder: plan.emptyFolders.append(name)
            case .content: plan.kept.append(name)
            case .link(let destination):
                if !isSame(destination, in: home, primary.appending(path: name)) { plan.linkedElsewhere.append(name) }
            }
        }
        if !names.contains("projects"), entry(at: home.appending(path: "projects").path(percentEncoded: false)) == .content {
            plan.kept.append("projects")
        }
        let projects = home.appending(path: "projects").path(percentEncoded: false)
        if case .link(let destination) = entry(at: projects) {
            plan.sharesConversations = isSame(destination, in: home, primary.appending(path: "projects"))
        } else {
            plan.sharesConversations = plan.links.contains("projects") || plan.emptyFolders.contains("projects")
        }
        return plan
    }

    static func apply(_ plan: Plan, home: URL, primary: URL) throws {
        for name in plan.emptyFolders + plan.links {
            let path = home.appending(path: name).path(percentEncoded: false)
            switch entry(at: path) {
            case .emptyFolder: guard FileLinks.removeEmptyFolder(at: path) else { continue }
            case .missing: break
            default: continue
            }
            try FileLinks.make(at: path, to: primary.appending(path: name).path(percentEncoded: false))
        }
    }

    static func prepareNewHome(_ home: URL, primary: URL) throws {
        let projects = primary.appending(path: "projects")
        if entry(at: projects.path(percentEncoded: false)) == .missing {
            try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
        }
        try apply(plan(home: home, primary: primary), home: home, primary: primary)
    }

    static func unlinkShared(home: URL) throws {
        let fileManager = FileManager.default
        let path = home.path(percentEncoded: false)
        guard case .content = entry(at: path) else { return }
        for name in try fileManager.contentsOfDirectory(atPath: path) {
            let entryPath = home.appending(path: name).path(percentEncoded: false)
            if case .link = entry(at: entryPath), !FileLinks.remove(at: entryPath) {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: entryPath])
            }
        }
    }

    private enum Entry: Equatable {
        case missing, emptyFolder, content
        case link(String)
    }

    private static func entry(at path: String) -> Entry {
        if let destination = FileLinks.destination(at: path) { return .link(destination) }
        let fileManager = FileManager.default
        guard let attributes = try? fileManager.attributesOfItem(atPath: path) else { return .missing }
        if attributes[.type] as? FileAttributeType == .typeDirectory,
           (try? fileManager.contentsOfDirectory(atPath: path))?.isEmpty == true {
            return .emptyFolder
        }
        return .content
    }

    private static func isFolder(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDirectory)
            && isDirectory.boolValue
    }

    private static func isSame(_ destination: String, in home: URL, _ url: URL) -> Bool {
        guard !destination.isEmpty else { return false }
        let target = PathRules.current.url(for: destination, in: home)
        return ProjectSidebarPresentation.normalizedPath(for: target.resolvingSymlinksInPath())
            == ProjectSidebarPresentation.normalizedPath(for: url.resolvingSymlinksInPath())
    }
}
