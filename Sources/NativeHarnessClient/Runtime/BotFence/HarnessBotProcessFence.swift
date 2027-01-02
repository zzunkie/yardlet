import Foundation

struct BotProcessLaunch: Equatable, Sendable {
    var executable: String
    var arguments: [String]
    var environment: [String: String]
    var workspace: String
}

final class HarnessBotProcessFence: @unchecked Sendable {
    typealias ProxyStart = @Sendable (BotEgressPolicy, String?) throws -> any BotEgressProxying

    let kind: HarnessKind
    let policy: HarnessBotSessionPolicy
    private let keptHome: URL
    private let fencing: any BotProcessFencing
    private let startProxy: ProxyStart
    private let personalHome: URL
    private let lock = NSLock()
    private var proxy: (any BotEgressProxying)?
    private var scratch: URL?
    private var sockets: [String] = []
    private var toolServer: String?

    init?(kind: HarnessKind, policy: HarnessBotSessionPolicy, fencing: any BotProcessFencing = BotProcessFences.current,
          personalHome: URL = FileManager.default.homeDirectoryForCurrentUser,
          startProxy: @escaping ProxyStart = { try BotEgressProxies.start($0, socketPath: $1) }) {
        guard let home = policy.home, HarnessBotProcessPlans.plan(for: kind, policy: policy, home: home) != nil else {
            return nil
        }
        self.kind = kind
        self.policy = policy
        keptHome = home
        self.fencing = fencing
        self.personalHome = personalHome
        self.startProxy = startProxy
    }

    var isAvailable: Bool { fencing.availability == .available }

    var usesOwnHome: Bool { policy.withoutTools || policy.turnsOffMemory || policy.readsOnly }

    var home: URL {
        guard usesOwnHome else { return keptHome }
        return lock.withLock { scratch }?.appending(path: "home", directoryHint: .isDirectory) ?? keptHome
    }

    var conversationRoot: URL? {
        plan.conversationFolder.map { home.appending(path: $0, directoryHint: .isDirectory) }
    }

    func attach(toolServer name: String?, socket: String?) {
        lock.withLock {
            toolServer = name
            if let socket, !socket.isEmpty, !sockets.contains(socket) { sockets.append(socket) }
        }
    }

    var plan: HarnessBotProcessPlan {
        let name = lock.withLock { toolServer }
        return HarnessBotProcessPlans.plan(for: kind, policy: policy, home: home, toolServer: name) ?? HarnessBotProcessPlan()
    }

    func wrap(_ launch: BotProcessLaunch, includePlanArguments: Bool = true) throws -> BotFencedLaunch {
        let temporary = try lock.withLock { () -> URL in
            let temporary = try scratch ?? Self.makeScratch()
            scratch = temporary
            return temporary
        }
        let home = home
        let plan = plan
        let workspace = URL(filePath: launch.workspace, directoryHint: .isDirectory)
        try prepare(plan, home: home, workspace: workspace)
        let proxy = try lock.withLock { () -> any BotEgressProxying in
            if let proxy = self.proxy { return proxy }
            let socket = fencing.needsProxySocket
                ? temporary.appending(path: "p.sock").path(percentEncoded: false) : nil
            let started = try startProxy(BotEgressPolicy(rules: plan.egress), socket)
            self.proxy = started
            return started
        }
        var environment = launch.environment
        for (key, value) in plan.environment { environment[key] = value }
        let locked = plan.locked.map { home.appending(path: $0).path(percentEncoded: false) }
            + plan.lockedInWorkspace.map { workspace.appending(path: $0).path(percentEncoded: false) }
        let arguments = includePlanArguments
            ? (plan.leadingArguments + launch.arguments + plan.arguments)
            : launch.arguments
        var deniedReadFolders: [String] = []
        var allowedReadFolders: [String] = []
        if policy.withoutTools {
            deniedReadFolders = [personalHome.path(percentEncoded: false)]
            let execURL = URL(filePath: launch.executable)
            let execDirs = [
                execURL.deletingLastPathComponent().path(percentEncoded: false),
                execURL.resolvingSymlinksInPath().deletingLastPathComponent().path(percentEncoded: false),
            ]
            var seen = Set<String>()
            let candidates = [
                temporary.path(percentEncoded: false),
                home.path(percentEncoded: false),
                launch.workspace,
            ] + execDirs + plan.readableInPersonalHome.map {
                personalHome.appending(path: $0).path(percentEncoded: false)
            }
            for candidate in candidates where seen.insert(candidate).inserted {
                allowedReadFolders.append(candidate)
            }
        }
        return try fencing.fence(BotFenceRequest(
            executable: launch.executable, arguments: arguments, environment: environment,
            workspace: launch.workspace, temporary: temporary.path(percentEncoded: false),
            writable: [.folder(home.path(percentEncoded: false))], proxyPort: proxy.port, proxySocket: proxy.socketPath,
            reachableSockets: lock.withLock { sockets }, locked: locked,
            deniedReadFolders: deniedReadFolders, allowedReadFolders: allowedReadFolders,
            reachesItselfOverLoopback: plan.reachesItselfOverLoopback,
            writesWorkspace: !policy.readsOnly && !policy.withoutTools))
    }

    func stop() {
        let (stopping, temporary) = lock.withLock { () -> ((any BotEgressProxying)?, URL?) in
            defer { proxy = nil; scratch = nil }
            return (proxy, scratch)
        }
        stopping?.stop()
        if let temporary { try? BotFiles.remove(temporary) }
    }

    private static func makeScratch() throws -> URL {
        let name = "yb-" + UUID().uuidString.prefix(8).lowercased()
        let folder = FileManager.default.temporaryDirectory.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        return folder
    }

    private func prepare(_ plan: HarnessBotProcessPlan, home: URL, workspace: URL) throws {
        for folder in [home.deletingLastPathComponent(), home] where BotFiles.isLink(folder) {
            throw BotFilesError.linked(folder.lastPathComponent)
        }
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var files = plan.files
        if let name = plan.instructionsFile { files[name] = personalInstructions() }
        for (path, text) in files.sorted(by: { $0.key < $1.key }) {
            let folder = try Self.plainFolder((path as NSString).deletingLastPathComponent, in: home)
            try BotFiles.write(text, named: (path as NSString).lastPathComponent, in: folder, root: home)
        }
        for (path, text) in plan.workspaceFiles.sorted(by: { $0.key < $1.key }) {
            let folder = try Self.plainFolder((path as NSString).deletingLastPathComponent, in: workspace)
            try BotFiles.write(text, named: (path as NSString).lastPathComponent, in: folder, root: workspace)
        }
        for path in plan.folders { _ = try Self.plainFolder(path, in: home) }
        for path in plan.lockedInWorkspace where plan.workspaceFiles[path] == nil {
            _ = try Self.plainFolder(path, in: workspace)
        }
    }

    private func personalInstructions() -> String {
        guard let global = HarnessCatalog.descriptor(for: kind)?.globalInstructions,
              let path = InstructionSourceProjection.firstExisting(
                  in: personalHome.appending(path: global.configFolder, directoryHint: .isDirectory),
                  fileNames: global.files),
              let data = try? Data(contentsOf: URL(filePath: path)) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    static func plainFolder(_ relative: String, in root: URL) throws -> URL {
        var folder = root
        for part in relative.split(separator: "/").map(String.init) where !part.isEmpty {
            guard part != ".", part != ".." else { throw BotFilesError.outside(relative) }
            folder = folder.appending(path: part, directoryHint: .isDirectory)
            var isFolder: ObjCBool = false
            if BotFiles.isLink(folder) || (BotFiles.exists(folder)
                && !(FileManager.default.fileExists(atPath: folder.path(percentEncoded: false), isDirectory: &isFolder)
                     && isFolder.boolValue)) {
                try BotFiles.remove(folder)
            }
            if !BotFiles.exists(folder) { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false) }
        }
        try BotFiles.checkFolder(folder, in: root)
        return folder
    }
}
