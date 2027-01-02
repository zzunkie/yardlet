import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Observation
import YardletRemote

extension RemoteHostStore {
    static func file(_ file: URL) -> RemoteHostStore {
        RemoteHostStore(fileURL: file) { event in
            switch event {
            case .unreadable: StateFile.reportUnreadable(file)
            case .saved(let saved): StateFile.report(file, saved: saved)
            }
        }
    }
}

extension RemoteHostConnection.Timing {
    static var desktop: Self {
        var timing = Self()
        timing.backoff = RemoteHostDirectory.offlineBackoff
        return timing
    }
}

@MainActor
@Observable
final class RemoteHostDirectory {
    nonisolated static let offlineBackoff: [TimeInterval] = [5, 15, 30, 60, 180, 300]

    nonisolated static func retryDelay(afterFailures failures: Int) -> TimeInterval {
        offlineBackoff[min(max(failures, 0), offlineBackoff.count - 1)]
    }

    enum PairingFailure: Error, Equatable {
        case notALink
        case linkSpent
        case keyUnavailable
        case unreachable(String)
        case proxyWantsSignIn(String)
        case refused(String)

        var message: String {
            switch self {
            case .notALink: HostWords.notAPairingLink
            case .linkSpent: HostWords.pairingLinkSpent + " " + HostWords.linuxPairing
            case .keyUnavailable: HostWords.pairingKeyUnavailable
            case let .unreachable(name): L10n.format("Can't reach %@. Check that it's awake and that remote connections are on.", name)
            case let .proxyWantsSignIn(name): L10n.format("Can't reach %@.", name) + " " + ProxySignIn.words
            case let .refused(name): L10n.format("%@ didn't accept the connection.", name)
            }
        }
    }

    private(set) var hosts: [RemoteSavedHost]
    private(set) var openHostIDs: Set<String> = []
    private(set) var removing: Set<String> = []
    nonisolated static let forgetLimit: TimeInterval = 6
    private(set) var cachedSidebars: [String: RemoteSidebarSnapshot] = [:]
    private(set) var isAutoConnecting = false
    private(set) var isAutoConnectPaused = false
    var openedLink: String?
    @ObservationIgnored var openHostWindow: ((String) -> Void)?
    @ObservationIgnored var bringsHostWindowForward = false
    @ObservationIgnored var openConnectWindow: (() -> Void)?
    @ObservationIgnored private var models: [String: RemoteHostModel] = [:]
    @ObservationIgnored private var lastLists: [String: (projects: [RemoteProject], tasks: [RemoteTask],
                                                         snapshot: RemoteSidebarSnapshot)] = [:]
    @ObservationIgnored private var stopWatchingNetwork: (() -> Void)?
    @ObservationIgnored private var networkCheck: Task<Void, Never>?
    @ObservationIgnored private let store: RemoteHostStore
    var isListUnreadable: Bool { store.isUnreadable }
    @ObservationIgnored private let keys: any RemoteClientKeyStoring
    @ObservationIgnored private let hello: RemoteHandshakeHello
    @ObservationIgnored private let timing: RemoteHostConnection.Timing
    @ObservationIgnored private let cacheRoot: URL?
    @ObservationIgnored private let discovery: RemoteHostDiscovery?
    @ObservationIgnored var onAttention: ((RemoteHostModel, RemoteEvent) -> Void)?
    @ObservationIgnored var onWithdrawTaskNotification: ((String, String) -> Void)?
    @ObservationIgnored var copyText: (String) -> Void = { _ in }
    @ObservationIgnored private var deskReporter: RemoteDeskReporter?

    init(store: RemoteHostStore, keys: any RemoteClientKeyStoring, hello: RemoteHandshakeHello,
         timing: RemoteHostConnection.Timing = .desktop, cacheRoot: URL? = nil,
         discovery: RemoteHostDiscovery? = nil) {
        self.store = store
        self.keys = keys
        self.hello = hello
        self.timing = timing
        self.cacheRoot = cacheRoot
        self.discovery = discovery
        hosts = store.all()
        if let cacheRoot {
            if !store.isUnreadable { RemoteHostCache.removeAll(in: cacheRoot, except: Set(hosts.map(\.id))) }
            let hostIDs = hosts.map(\.id)
            Task { [weak self] in
                let loaded = await RemoteSidebarCache.load(in: cacheRoot, hostIDs: hostIDs)
                self?.adoptCachedSidebars(loaded)
            }
        }
    }

    private func adoptCachedSidebars(_ loaded: [String: RemoteSidebarSnapshot]) {
        for (hostID, snapshot) in loaded where host(hostID) != nil && cachedSidebars[hostID] == nil {
            cachedSidebars[hostID] = snapshot
        }
    }

    private func keepSidebar(of model: RemoteHostModel) {
        if let snapshot = lastList(of: model) { cachedSidebars[model.id] = snapshot }
        lastLists[model.id] = nil
    }

    private func lastList(of model: RemoteHostModel) -> RemoteSidebarSnapshot? {
        guard model.hasSnapshot else { return nil }
        if let kept = lastLists[model.id], kept.projects == model.projects, kept.tasks == model.tasks,
           kept.snapshot.savedAt == model.listedAt {
            return kept.snapshot
        }
        let snapshot = RemoteSidebarSnapshot(hostID: model.id, projects: model.projects, tasks: model.tasks,
                                             savedAt: model.listedAt)
        lastLists[model.id] = (model.projects, model.tasks, snapshot)
        return snapshot
    }

    var sidebarHosts: [MultiHostSidebarProjection.RemoteHost] {
        _ = openHostIDs
        return hosts.map(sidebarHost)
    }

    func sidebarHost(_ id: String) -> MultiHostSidebarProjection.RemoteHost? {
        _ = openHostIDs
        return host(id).map(sidebarHost)
    }

    private func sidebarHost(_ saved: RemoteSavedHost) -> MultiHostSidebarProjection.RemoteHost {
        let live = models[saved.id]
        let state = live?.listedConnection ?? .offline
        guard let live, live.hasSnapshot else {
            return Self.sidebarHost(saved, state: state, live: nil, cached: cachedSidebars[saved.id])
        }
        if state == .connected {
            return Self.sidebarHost(saved, name: live.name, state: state, live: (live.sidebar, .remote(live)), cached: nil)
        }
        return Self.sidebarHost(saved, name: live.name, state: state, live: nil,
                                cached: lastList(of: live) ?? cachedSidebars[saved.id])
    }

    func liveModel(_ hostID: String) -> RemoteHostModel? {
        _ = openHostIDs
        return models[hostID]
    }

    static func sidebarHost(_ saved: RemoteSavedHost, name: String? = nil, state: DesktopHostConnectionState,
                            live: (sidebar: RemoteSidebarMirror, capabilities: DesktopHostCapabilities)?,
                            cached: RemoteSidebarSnapshot?) -> MultiHostSidebarProjection.RemoteHost {
        if let live, state == .connected {
            return MultiHostSidebarProjection.RemoteHost(
                id: saved.id, name: name ?? saved.name, connection: state, autoConnect: saved.connectsAutomatically,
                capabilities: live.capabilities, sidebar: live.sidebar)
        }
        return MultiHostSidebarProjection.RemoteHost(
            id: saved.id, name: name ?? saved.name, connection: state, autoConnect: saved.connectsAutomatically,
            capabilities: DesktopHostCapabilities(), sidebar: cached?.mirror ?? RemoteSidebarMirror(),
            cachedAt: cached?.savedAt ?? saved.lastConnectedAt)
    }

    func startAutoConnect() {
        isAutoConnecting = true
        isAutoConnectPaused = false
        for saved in hosts where saved.connectsAutomatically {
            _ = model(for: saved.id)
        }
    }

    func pauseAutoConnect() {
        guard !isAutoConnectPaused else { return }
        isAutoConnectPaused = true
        for model in models.values { model.pauseReconnecting() }
    }

    func followNetwork(_ watch: (@escaping @Sendable () -> Void) -> (() -> Void)?) {
        guard stopWatchingNetwork == nil else { return }
        stopWatchingNetwork = watch { [weak self] in
            Task { @MainActor in self?.networkChanged() }
        }
    }

    func networkChanged(settling: Duration = .seconds(1)) {
        guard networkCheck == nil else { return }
        networkCheck = Task { [weak self] in
            try? await Task.sleep(for: settling)
            guard let self else { return }
            networkCheck = nil
            networkMoved()
        }
    }

    private func networkMoved() {
        for model in models.values { model.networkMoved() }
    }

    func wakeAutoConnect() {
        networkMoved()
        guard isAutoConnectPaused else { return }
        isAutoConnectPaused = false
        for saved in hosts where saved.connectsAutomatically {
            if let model = models[saved.id] {
                model.resumeReconnecting()
            } else if isAutoConnecting {
                _ = model(for: saved.id)
            }
        }
    }

    func reconnectNow(hostID: String) {
        if let model = models[hostID] {
            model.reconnectNow()
        } else {
            _ = model(for: hostID)
        }
    }

    func setAutoConnect(_ on: Bool, for hostID: String) {
        guard var saved = store.host(hostID), saved.connectsAutomatically != on else { return }
        saved.autoConnect = on ? nil : false
        store.save(saved)
        hosts = store.all()
        if !on {
            models[hostID]?.pauseReconnecting()
        } else if !isAutoConnectPaused, let model = models[hostID] {
            model.resumeReconnecting()
        } else if isAutoConnecting, !isAutoConnectPaused {
            _ = model(for: hostID)
        }
    }

    func host(_ id: String) -> RemoteSavedHost? {
        hosts.first { $0.id == id }
    }

    var openModels: [RemoteHostModel] {
        _ = openHostIDs
        return hosts.compactMap { models[$0.id] }
    }

    var connectedModels: [RemoteHostModel] {
        openModels.filter(\.isConnected)
    }

    func reportDeskPresence() {
        guard deskReporter == nil else { return }
        deskReporter = RemoteDeskReporter { [weak self] in self?.openModels ?? [] }
        deskReporter?.start()
    }

    var attentionBadgeCount: Int {
        openModels.reduce(0) { $0 + $1.attentionBadgeCount }
    }

    func model(for hostID: String) -> RemoteHostModel? {
        if let model = models[hostID] { return model }
        guard let host = store.host(hostID), let key = keys.load(hostID: hostID) else { return nil }
        let cache = cacheRoot.flatMap { RemoteHostCache.folder(in: $0, hostID: hostID) }.map { RemoteHostCache(folder: $0) }
        let model = RemoteHostModel(host: host, clientKey: key, hello: hello, store: store, timing: timing,
                                    cache: cache, discovery: discovery)
        model.onAttention = { [weak self, weak model] event in
            guard let self, let model else { return }
            onAttention?(model, event)
        }
        model.onWithdrawTaskNotification = { [weak self] taskID in
            self?.onWithdrawTaskNotification?(hostID, taskID)
        }
        model.browser.copyText = { [weak self] text in self?.copyText(text) }
        models[hostID] = model
        openHostIDs.insert(hostID)
        model.start(retrying: host.connectsAutomatically && !isAutoConnectPaused)
        return model
    }

    func receive(link: URL) {
        openedLink = link.absoluteString
        openConnectWindow?()
    }

    func reveal(hostID: String, taskID: String) {
        guard let model = model(for: hostID) else { return }
        model.reveal(taskID)
        openHostWindow?(hostID)
    }

    func opensAlone(_ hostID: String) -> Bool {
        bringsHostWindowForward && openHostWindow != nil && hosts.contains { $0.id == hostID }
    }

    func allowOnce(hostID: String, taskID: String, requestID: String) async -> Bool {
        guard let model = models[hostID] else { return false }
        return await model.allowOnce(taskID: taskID, requestID: requestID)
    }

    func close(_ hostID: String) {
        if let model = models.removeValue(forKey: hostID) {
            keepSidebar(of: model)
            for task in model.tasks { onWithdrawTaskNotification?(hostID, task.id) }
            model.stop()
        }
        openHostIDs.remove(hostID)
        hosts = store.all()
    }

    func persistNow() {
        for model in models.values {
            model.files.savePanels()
            model.mailbox.putWritingAside()
        }
    }

    static func joined(link text: String) -> String { text.filter { !$0.isWhitespace } }

    func pair(link text: String) async throws -> RemoteSavedHost {
        guard let url = URL(string: Self.joined(link: text)),
              let link = RemoteSecurePairingURL.parse(url) else { throw PairingFailure.notALink }
        let key = RemoteKeyPair.generate()
        let reply: RemoteHandshakeReply
        do {
            reply = try await RemoteHostConnection.pair(link, clientKey: key, hello: hello, timing: timing)
        } catch let failure as RemoteClientSocket.Failure {
            switch failure.error?.code {
            case .pairingUnavailable?, .pairingInvalid?: throw PairingFailure.linkSpent
            case nil where failure.reason == RemoteRelayClient.proxyWantsSignIn: throw PairingFailure.proxyWantsSignIn(link.name)
            case nil: throw PairingFailure.unreachable(link.name)
            default: throw PairingFailure.refused(link.name)
            }
        }
        let earlier = store.host(key: link.macKey)
        var host = earlier ?? RemoteSavedHost(name: link.name, hostKey: link.macKey, direct: link.hosts,
                                              relayURL: link.relayURL, room: link.room, alternateRelayURL: link.alternateRelayURL)
        if earlier != nil {
            models.removeValue(forKey: host.id)?.stop()
            host.direct = link.hosts + host.direct.filter { !link.hosts.contains($0) }
        }
        host.update(from: reply)
        keys.save(key, hostID: host.id)
        store.save(host)
        hosts = store.all()
        return host
    }

    func connect(to mac: RemoteAccountClient.Mac, service: RemoteControlService,
                 onCode: @escaping @Sendable (String) -> Void) async throws -> RemoteSavedHost {
        guard let relay = service.relayURL, let accountID = service.account?.id,
              let publicKey = RemoteEncoding.data(base64url: mac.macKey), publicKey.count == 32 else {
            throw PairingFailure.refused(mac.name)
        }
        if let host = store.host(key: publicKey) {
            guard keys.load(hostID: host.id) != nil else { throw PairingFailure.keyUnavailable }
            return host
        }
        var host = RemoteSavedHost(name: mac.name, hostKey: publicKey, direct: [])
        let key = RemoteKeyPair.generate()
        keys.save(key, hostID: host.id)
        var enrolled = false
        defer { if !enrolled { keys.delete(hostID: host.id) } }
        guard keys.load(hostID: host.id) == key else { throw PairingFailure.keyUnavailable }
        var nearby: [String] = []
        let (found, addresses) = AsyncStream<[String]>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let stop = discovery?.watch(RemoteIdentity.discoveryID(for: publicKey)) { resolved in
            nearby = resolved
            if !resolved.isEmpty { addresses.yield(resolved) }
        }
        let deadline = Task { [timing] in
            try? await Task.sleep(for: .seconds(timing.directTimeout))
            addresses.finish()
        }
        defer {
            stop?()
            deadline.cancel()
            addresses.finish()
        }
        var greeting = hello
        greeting.accountGrant = try await service.accountGrant(for: mac, key: key.publicKey, accountID: accountID)
        try Task.checkCancellation()
        var target = RemoteHostTarget(hostKey: publicKey, direct: nearby, relayURL: relay.absoluteString, room: mac.room)
        let reply: RemoteHandshakeReply
        do {
            reply = try await RemoteHostConnection.link(target, clientKey: key, hello: greeting, timing: timing, onCode: onCode)
        } catch let failure as RemoteHostConnection.LinkFailure {
            guard case .unreachable = failure, target.direct.isEmpty, stop != nil else { throw failure }
            var resolved = found.makeAsyncIterator()
            guard let direct = await resolved.next() else { throw failure }
            try Task.checkCancellation()
            target = RemoteHostTarget(hostKey: publicKey, direct: direct)
            reply = try await RemoteHostConnection.link(target, clientKey: key, hello: greeting, timing: timing, onCode: onCode)
        }
        host.direct = target.direct
        host.update(from: reply)
        if reply.pending == true {
            host.room = mac.room
            host.relayURL = relay.absoluteString
        } else if host.direct.isEmpty && host.relayURL == nil {
            host.room = mac.room
            host.relayURL = target.relayURL
        }
        store.save(host)
        enrolled = true
        hosts = store.all()
        return host
    }

    func forget(_ hostID: String) async {
        guard removing.insert(hostID).inserted else { return }
        defer { removing.remove(hostID) }
        if let model = models[hostID], model.isConnected {
            await RemoteServer.waitAtMost(Self.forgetLimit) { @MainActor in _ = await model.response(to: .forgetDevice) }
        } else if models[hostID] == nil, let target = store.host(hostID)?.target, let key = keys.load(hostID: hostID) {
            await Self.askToForget(target: target, key: key, hello: hello, timing: timing)
        }
        if let model = models.removeValue(forKey: hostID) {
            for task in model.tasks { onWithdrawTaskNotification?(hostID, task.id) }
            model.mailbox.writing.stopSaving()
            model.stop()
        }
        openHostIDs.remove(hostID)
        cachedSidebars[hostID] = nil
        lastLists[hostID] = nil
        if let folder = cacheRoot.flatMap({ RemoteHostCache.folder(in: $0, hostID: hostID) }) { RemoteHostCache.remove(folder) }
        MailPictureSendersStore(defaults: .yardlet, host: hostID).save([:])
        keys.delete(hostID: hostID)
        store.remove(hostID)
        hosts = store.all()
    }

    private static func askToForget(target: RemoteHostTarget, key: RemoteKeyPair, hello: RemoteHandshakeHello,
                                    timing: RemoteHostConnection.Timing) async {
        var timing = timing
        timing.backoff = [5]
        let connection = RemoteHostConnection(target: target, clientKey: key, hello: hello, timing: timing)
        let deadline = Task {
            try? await Task.sleep(for: .seconds(forgetLimit))
            await connection.stop()
        }
        await connection.start()
        for await inbound in connection.inbound {
            switch inbound {
            case .state(.connected):
                _ = await connection.send(id: "forget", .forgetDevice)
            case .response, .state(.revoked), .state(.stopped), .state(.waiting):
                deadline.cancel()
                await connection.stop()
                return
            default:
                continue
            }
        }
    }
}
