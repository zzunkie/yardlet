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
    let home: URL
    private let fencing: any BotProcessFencing
    private let startProxy: ProxyStart
    private let lock = NSLock()
    private var proxy: (any BotEgressProxying)?
    private var sockets: [String] = []
    private var toolServer: String?

    init?(kind: HarnessKind, policy: HarnessBotSessionPolicy, fencing: any BotProcessFencing = BotProcessFences.current,
          startProxy: @escaping ProxyStart = { try BotEgressProxies.start($0, socketPath: $1) }) {
        guard let home = policy.home, HarnessBotProcessPlans.plan(for: kind, policy: policy, home: home) != nil else {
            return nil
        }
        self.kind = kind
        self.policy = policy
        self.home = home
        self.fencing = fencing
        self.startProxy = startProxy
    }

    var isAvailable: Bool { fencing.availability == .available }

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

    func wrap(_ launch: BotProcessLaunch) throws -> BotFencedLaunch {
        let plan = plan
        try prepareHome(plan)
        let temporary = home.appending(path: "tmp", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        let proxy = try lock.withLock {
            if let proxy = self.proxy { return proxy }
            let socket = fencing.needsProxySocket
                ? home.appending(path: "proxy.sock").path(percentEncoded: false) : nil
            let started = try startProxy(BotEgressPolicy(rules: plan.egress), socket)
            self.proxy = started
            return started
        }
        var environment = launch.environment
        for (key, value) in plan.environment { environment[key] = value }
        let homePath = home.path(percentEncoded: false)
        return try fencing.fence(BotFenceRequest(
            executable: launch.executable, arguments: launch.arguments + plan.arguments, environment: environment,
            workspace: launch.workspace, temporary: temporary.path(percentEncoded: false),
            writable: [.folder(homePath)], proxyPort: proxy.port, proxySocket: proxy.socketPath,
            reachableSockets: lock.withLock { sockets },
            locked: plan.locked.map { home.appending(path: $0).path(percentEncoded: false) },
            reachesItselfOverLoopback: plan.reachesItselfOverLoopback))
    }

    func stop() {
        let stopping = lock.withLock { () -> (any BotEgressProxying)? in
            defer { proxy = nil }
            return proxy
        }
        stopping?.stop()
    }

    private func prepareHome(_ plan: HarnessBotProcessPlan) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: home, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for (path, text) in plan.files {
            let url = home.appending(path: path)
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if (try? String(contentsOf: url, encoding: .utf8)) != text {
                try Data(text.utf8).write(to: url, options: .atomic)
            }
        }
    }
}
