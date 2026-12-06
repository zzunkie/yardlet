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

@MainActor
@Observable
final class RemoteHostDirectory {
    enum PairingFailure: Error, Equatable {
        case notALink
        case linkSpent
        case keyUnavailable
        case unreachable(String)
        case refused(String)

        var message: String {
            switch self {
            case .notALink: L10n.string("This isn't a Yardlet connection link. Copy it again from Settings › Remote on the other Mac.")
            case .linkSpent: L10n.string("This link was already used or has expired. Make a new one in Settings › Remote on the other Mac.")
            case .keyUnavailable: L10n.string("Couldn’t access the connection key. Unlock your keychain and try again.")
            case let .unreachable(name): L10n.format("Can't reach %@. Check that it's awake and that remote connections are on.", name)
            case let .refused(name): L10n.format("%@ didn't accept the connection.", name)
            }
        }
    }

    private(set) var hosts: [RemoteSavedHost]
    private(set) var openHostIDs: Set<String> = []
    var openedLink: String?
    @ObservationIgnored var openHostWindow: ((String) -> Void)?
    @ObservationIgnored var openConnectWindow: (() -> Void)?
    @ObservationIgnored private var models: [String: RemoteHostModel] = [:]
    @ObservationIgnored private let store: RemoteHostStore
    @ObservationIgnored private let keys: any RemoteClientKeyStoring
    @ObservationIgnored private let hello: RemoteHandshakeHello
    @ObservationIgnored private let timing: RemoteHostConnection.Timing
    @ObservationIgnored private let cacheRoot: URL?
    @ObservationIgnored private let discovery: RemoteHostDiscovery?
    @ObservationIgnored var onAttention: ((RemoteHostModel, RemoteEvent) -> Void)?
    @ObservationIgnored var onWithdrawTaskNotification: ((String, String) -> Void)?
    @ObservationIgnored var copyText: (String) -> Void = { _ in }

    init(store: RemoteHostStore, keys: any RemoteClientKeyStoring, hello: RemoteHandshakeHello,
         timing: RemoteHostConnection.Timing = .init(), cacheRoot: URL? = nil,
         discovery: RemoteHostDiscovery? = nil) {
        self.store = store
        self.keys = keys
        self.hello = hello
        self.timing = timing
        self.cacheRoot = cacheRoot
        self.discovery = discovery
        hosts = store.all()
        if let cacheRoot { RemoteHostCache.removeAll(in: cacheRoot, except: Set(hosts.map(\.id))) }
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

    var attentionBadgeCount: Int {
        connectedModels.reduce(0) { $0 + $1.attentionBadgeCount }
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
        model.start()
        return model
    }

    func receive(link: URL) {
        openedLink = link.absoluteString
        openConnectWindow?()
    }

    func reveal(hostID: String, taskID: String) {
        guard let model = model(for: hostID) else { return }
        model.select(.task(taskID))
        openHostWindow?(hostID)
    }

    func allowOnce(hostID: String, taskID: String, requestID: String) async -> Bool {
        guard let model = models[hostID] else { return false }
        return await model.allowOnce(taskID: taskID, requestID: requestID)
    }

    func close(_ hostID: String) {
        if let model = models.removeValue(forKey: hostID) {
            for task in model.tasks { onWithdrawTaskNotification?(hostID, task.id) }
            model.stop()
        }
        openHostIDs.remove(hostID)
        hosts = store.all()
    }

    func persistNow() {
        for model in models.values { model.files.savePanels() }
    }

    func pair(link text: String) async throws -> RemoteSavedHost {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              let link = RemoteSecurePairingURL.parse(url) else { throw PairingFailure.notALink }
        let key = RemoteKeyPair.generate()
        let reply: RemoteHandshakeReply
        do {
            reply = try await RemoteHostConnection.pair(link, clientKey: key, hello: hello, timing: timing)
        } catch let failure as RemoteClientSocket.Failure {
            switch failure.error?.code {
            case .pairingUnavailable?, .pairingInvalid?: throw PairingFailure.linkSpent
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
        if let model = models[hostID], model.isConnected {
            _ = await model.response(to: .forgetDevice)
        } else if models[hostID] == nil, let target = store.host(hostID)?.target, let key = keys.load(hostID: hostID) {
            await Self.askToForget(target: target, key: key, hello: hello, timing: timing)
        }
        if let model = models.removeValue(forKey: hostID) {
            for task in model.tasks { onWithdrawTaskNotification?(hostID, task.id) }
            model.stop()
        }
        openHostIDs.remove(hostID)
        if let folder = cacheRoot.flatMap({ RemoteHostCache.folder(in: $0, hostID: hostID) }) { RemoteHostCache.remove(folder) }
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
            try? await Task.sleep(for: .seconds(6))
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
