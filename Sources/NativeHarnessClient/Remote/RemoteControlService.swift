import Foundation
import Observation
import YardletRemote

@MainActor
@Observable
final class RemoteControlService {
    static let enabledKey = "Yardlet.remote.enabled"
    static let relayEnabledKey = "Yardlet.remote.relay"
    static let relayURLKey = "Yardlet.remote.relayURL"
    static let keepAwakeKey = "Yardlet.remote.keepAwakeOnPower"
    static let accountKey = "Yardlet.remote.account"
    static let relayURLEnvironmentKey = "YARDLET_REMOTE_RELAY_URL"
    nonisolated static let builtInRelayURLKey = "YardletRelayURL"
    static let relayAlternateURLKey = "Yardlet.remote.relayAlternateURL"
    static let relayAlternateURLEnvironmentKey = "YARDLET_REMOTE_RELAY_ALTERNATE_URL"
    nonisolated static let builtInRelayAlternateURLKey = "YardletRelayAlternateURL"

    struct Pairing: Equatable {
        var expiresAt: Date
        var url: URL?
    }

    struct Reach: Equatable {
        var direct: Bool
        var tailscale: Bool
        var relay: RemoteRelayClient.State?
        var directFailure: String?
        var isKeyUnavailable = false
    }

    private(set) var isEnabled: Bool
    private(set) var isRelayEnabled: Bool
    private(set) var keepsAwakeOnPower: Bool
    var secureState: RemoteDirectListenerState = .stopped
    var relayState: RemoteRelayClient.State = .off
    private(set) var isKeyUnavailable = false
    private(set) var devices: [RemoteDevice] = []
    private(set) var connectedDeviceIDs: Set<String> = []
    private(set) var connectedPaths: [String: RemotePath] = [:]
    private(set) var linkRequest: RemoteLinkRequest?
    private(set) var pairing: Pairing?
    private(set) var pairedDeviceName: String?
    private(set) var pairedDeviceToConfirm: String?
    @ObservationIgnored private var lastPairedDeviceID: String?
    @ObservationIgnored private var pairingGeneration = 0
    @ObservationIgnored private var pendingDeactivations = 0
    @ObservationIgnored private var pendingStatus: RemoteServer.Status?
    @ObservationIgnored private var statusTask: Task<Void, Never>?
    private(set) var magicDNSName: String?
    private(set) var interfaceAddresses: [RemoteInterfaceAddress] = []
    private(set) var account: RemoteAccountClient.Account?
    private(set) var accountProviders: [String] = []
    private(set) var accountProvidersRead: Bool?
    private(set) var isSigningIn = false
    private(set) var accountError: String?
    private(set) var accountErrorCode: String?
    private(set) var browserSignInURL: URL?
    var awaitsBrowserSignIn: Bool { browserSignInURL != nil }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let environment: [String: String]
    @ObservationIgnored private let interfaces: @Sendable () -> [RemoteInterfaceAddress]
    @ObservationIgnored private let resolveName: @Sendable (String) -> String?
    @ObservationIgnored private let macName: String
    @ObservationIgnored let server: RemoteServer
    @ObservationIgnored private let deviceStore: RemoteDeviceStore
    @ObservationIgnored private let identityStore: RemoteIdentityLoader
    @ObservationIgnored private(set) var identity: RemoteIdentity?
    @ObservationIgnored private let listens: Bool
    @ObservationIgnored private let browserSignInLifetime: TimeInterval
    @ObservationIgnored private let platform: RemoteHostPlatform
    @ObservationIgnored private let builtInRelay: (url: String, alternate: String?)?
    @ObservationIgnored private var secureListener: (any RemoteDirectListening)?
    @ObservationIgnored private var relayClient: RemoteRelayClient?
    @ObservationIgnored private var accountGeneration = UUID()
    @ObservationIgnored private var missedAccount = false
    @ObservationIgnored private let accountToken: any RemoteSecretStoring
    @ObservationIgnored private let openInBrowser: @MainActor (URL) -> Bool
    @ObservationIgnored var openSettings: (() -> Void)?
    @ObservationIgnored private var browserSignIn: BrowserSignIn?
    @ObservationIgnored private var stopWatchingNetwork: (() -> Void)?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var startup: Task<Void, Never>?
    @ObservationIgnored private var activation: Task<Void, Never>?
    @ObservationIgnored private var pairingRequestID: UUID?
    @ObservationIgnored private var nameLookup: Task<Void, Never>?
    @ObservationIgnored private var lookedUpAddress: String?
    @ObservationIgnored private let isOnPower: @MainActor () -> Bool
    @ObservationIgnored private var releaseAwake: (() -> Void)?
    @ObservationIgnored private var powerCheck: Timer?
    @ObservationIgnored private var reachCheck: Task<Void, Never>?
    @ObservationIgnored private var reachNotices = 0
    private static let reachSettling: Duration = .milliseconds(500)

    init(
        bridge: any RemoteBridge,
        deviceStore: RemoteDeviceStore,
        audit: RemoteAuditLog?,
        identityStore: any RemoteIdentityStoring = RemoteMemoryIdentityStore(),
        accountToken: any RemoteSecretStoring = RemoteMemorySecret(),
        openInBrowser: @escaping @MainActor (URL) -> Bool = { _ in false },
        defaults: UserDefaults = .yardlet,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        platform: RemoteHostPlatform = .current,
        interfaces: (@Sendable () -> [RemoteInterfaceAddress])? = nil,
        resolveName: (@Sendable (String) -> String?)? = nil,
        listens: Bool = true,
        browserSignInLifetime: TimeInterval = 10 * 60,
        isOnPower: (@MainActor () -> Bool)? = nil,
        macName: String? = nil,
        appVersion: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    ) {
        let macName = macName ?? platform.computerName()
        self.platform = platform
        builtInRelay = platform.builtInRelay()
        self.defaults = defaults
        self.environment = environment
        self.interfaces = interfaces ?? platform.interfaces
        self.resolveName = resolveName ?? platform.resolveName
        self.macName = macName
        self.deviceStore = deviceStore
        self.identityStore = RemoteIdentityLoader(store: identityStore)
        self.accountToken = accountToken
        self.openInBrowser = openInBrowser
        self.listens = listens
        self.browserSignInLifetime = browserSignInLifetime
        self.isOnPower = isOnPower ?? platform.isOnPower
        isEnabled = defaults.bool(forKey: Self.enabledKey)
        isRelayEnabled = defaults.object(forKey: Self.relayEnabledKey) as? Bool ?? true
        keepsAwakeOnPower = defaults.bool(forKey: Self.keepAwakeKey)
        account = defaults.data(forKey: Self.accountKey)
            .flatMap { try? JSONDecoder().decode(RemoteAccountClient.Account.self, from: $0) }
        server = RemoteServer(
            configuration: RemoteServer.Configuration(server: RemoteServerInfo(name: macName, appVersion: appVersion),
                                                      macKey: nil),
            bridge: bridge, devices: deviceStore, audit: audit)
    }

    private var accountClient: RemoteAccountClient? {
        relayURL.map { url in
            platform.loadAccount.map { RemoteAccountClient(baseURL: url, load: $0) } ?? RemoteAccountClient(baseURL: url)
        }
    }

    func refreshAccount() async {
        guard isEnabled, !isSigningIn, let client = accountClient else { return }
        let generation = accountGeneration, wasRelayOpen = relayState == .connected
        await readAccountProviders(client)
        let saved = await withAccountToken { $0.load() }
        guard generation == accountGeneration else { return }
        guard let token = saved else {
            keep(account: nil)
            await server.setAcceptsLinks(false)
            return
        }
        guard let identity = await ensureIdentity() else { return }
        do {
            let current = try await client.account(token: token)
            guard generation == accountGeneration else { return }
            try await client.registerMac(token: token, identity: identity, name: macName, accountID: current.id)
            guard generation == accountGeneration else { return }
            keep(account: current)
            if missedAccount {
                missedAccount = false
                accountError = nil
                accountErrorCode = nil
            }
            await acceptAccountLinks(for: current.id)
        } catch let failure as RemoteAccountClient.Failure where failure.isUnauthorized {
            guard generation == accountGeneration else { return }
            await withAccountToken { $0.delete() }
            keep(account: nil)
            await server.setAcceptsLinks(false)
        } catch {
            guard generation == accountGeneration else { return }
            missedAccount = true
            failAccount(error, step: "refresh")
            if !wasRelayOpen, relayState == .connected { await refreshAccount() }
        }
    }

    func relayChanged(_ state: RemoteRelayClient.State) {
        relayState = state
        publishDirectory()
        if state == .connected, missedAccount { Task { await refreshAccount() } }
    }

    func refreshAccountPage() async {
        if let pending = browserSignIn, Date() >= pending.expires {
            setBrowserSignIn(nil)
        }
        if isEnabled { return await refreshAccount() }
        guard let client = accountClient else { return }
        await readAccountProviders(client)
        if account != nil, await withAccountToken({ $0.load() }) == nil { keep(account: nil) }
    }

    private func readAccountProviders(_ client: RemoteAccountClient) async {
        if let providers = try? await client.providers() {
            accountProviders = providers
            accountProvidersRead = true
        } else {
            accountProvidersRead = !accountProviders.isEmpty
        }
    }

    private func acceptAccountLinks(for accountID: String) async {
        await server.setAcceptsLinks(true) { [weak self] grant, key in
            await self?.redeem(grant, for: key, accountID: accountID) ?? false
        }
    }

    private func redeem(_ grant: String, for key: Data, accountID: String) async -> Bool {
        guard isEnabled, account?.id == accountID, let room = identity?.room, let client = accountClient,
              let token = await withAccountToken({ $0.load() }) else { return false }
        let accepted = try? await client.redeemLinkGrant(grant, token: token, room: room, clientKey: key)
        return accepted == true && isEnabled && account?.id == accountID && identity?.room == room
    }

    func otherAccountMacs() async throws -> [RemoteAccountClient.Mac] {
        guard let client = accountClient, let expected = account?.id else { return [] }
        let generation = accountGeneration
        let current: RemoteAccountClient.Account
        do {
            guard let token = await withAccountToken({ $0.load() }) else {
                throw RemoteAccountClient.Failure(status: 401, code: "unauthorized")
            }
            current = try await client.account(token: token)
        } catch let failure as RemoteAccountClient.Failure where failure.isUnauthorized {
            if generation == accountGeneration && account?.id == expected {
                keep(account: nil)
                await server.setAcceptsLinks(false)
            }
            throw failure
        }
        let local = await loadIdentity(create: false)
        guard current.id == expected, account?.id == expected, let local else { return [] }
        return (current.macs ?? []).filter { $0.room != local.room }
    }

    func accountGrant(for mac: RemoteAccountClient.Mac, key: Data, accountID: String) async throws -> String? {
        guard let client = accountClient, account?.id == accountID,
              let token = await withAccountToken({ $0.load() }) else { throw CancellationError() }
        let grant = try await client.linkGrant(token: token, room: mac.room, clientKey: key)
        guard account?.id == accountID else { throw CancellationError() }
        return grant
    }

    private func keep(account: RemoteAccountClient.Account?) {
        self.account = account
        if var kept = account {
            kept.macs = nil
            defaults.set(try? JSONEncoder().encode(kept), forKey: Self.accountKey)
        } else {
            defaults.removeObject(forKey: Self.accountKey)
        }
    }

    func signIn(with provider: String) async {
        guard let client = accountClient, !isSigningIn else { return }
        let generation = UUID()
        accountGeneration = generation
        setBrowserSignIn(nil)
        isSigningIn = true
        accountError = nil
        accountErrorCode = nil
        let identity = await ensureIdentity()
        guard generation == accountGeneration, let identity else {
            isSigningIn = false
            if generation == accountGeneration { failSignIn(HostWords.pairingKeyUnavailable, code: "identity_unavailable") }
            return
        }
        let pkce = RemoteAccountClient.PKCE()
        let state = RemoteEncoding.base64url(Data(RemoteRandom.bytes(16)))
        guard let url = client.startURL(provider: provider, pkce: pkce, state: state) else {
            isSigningIn = false
            return
        }
        setBrowserSignIn(BrowserSignIn(state: state, pkce: pkce, identity: identity, client: client, startURL: url,
                                       generation: generation, expires: Date().addingTimeInterval(browserSignInLifetime)))
        isSigningIn = false
        endBrowserSignInWhenItExpires(generation)
        if !openInBrowser(url), browserSignIn?.generation == generation {
            failSignIn(L10n.string("Yardlet could not open the browser to sign in."), code: "browser_openFailed")
        }
    }

    private func failSignIn(_ reason: String, code: String) {
        accountError = reason
        accountErrorCode = code
    }

    private func endBrowserSignInWhenItExpires(_ generation: UUID) {
        let lifetime = browserSignInLifetime
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(lifetime))
            self?.expireBrowserSignIn(generation)
        }
    }

    private func expireBrowserSignIn(_ generation: UUID) {
        guard browserSignIn?.generation == generation else { return }
        setBrowserSignIn(nil)
        failSignIn(L10n.string("The sign-in took too long. Sign in again."), code: "browser_expired")
    }

    private func setBrowserSignIn(_ pending: BrowserSignIn?) {
        browserSignIn = pending
        browserSignInURL = pending?.startURL
    }

    @discardableResult
    func receiveSignInCallback(_ callback: URL) -> Bool {
        guard RemoteAccountClient.isSignInCallback(callback), let pending = browserSignIn,
              pending.generation == accountGeneration, !isSigningIn else { return false }
        guard Date() < pending.expires else {
            expireBrowserSignIn(pending.generation)
            return false
        }
        guard URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems?
            .first(where: { $0.name == "state" })?.value == pending.state else { return false }
        setBrowserSignIn(nil)
        accountGeneration = UUID()
        accountError = nil
        accountErrorCode = nil
        isSigningIn = true
        Task {
            defer { isSigningIn = false }
            await finishSignIn(callback: callback, state: pending.state, pkce: pending.pkce, identity: pending.identity,
                               client: pending.client)
        }
        return true
    }

    private func finishSignIn(callback: URL, state: String, pkce: RemoteAccountClient.PKCE, identity: RemoteIdentity,
                              client: RemoteAccountClient) async {
        let generation = accountGeneration
        guard let code = RemoteAccountClient.code(from: callback, state: state) else {
            accountError = L10n.string("The sign-in did not finish.")
            let relayError = RemoteAccountClient.callbackError(from: callback)
            accountErrorCode = Self.safeCode(relayError.map { "relay_\($0)" } ?? "browser_noCode")
            return
        }
        do {
            let (token, signedIn) = try await client.exchange(code: code, pkce: pkce, deviceName: macName)
            guard generation == accountGeneration else { return }
            await withAccountToken { $0.save(token) }
            try await client.registerMac(token: token, identity: identity, name: macName, accountID: signedIn.id)
            guard generation == accountGeneration else { return }
            keep(account: signedIn)
            await acceptAccountLinks(for: signedIn.id)
        } catch is CancellationError {
            return
        } catch {
            guard generation == accountGeneration else { return }
            failAccount(error, step: "browser")
        }
    }

    private func failAccount(_ error: any Error, step: String) {
        accountError = error.localizedDescription
        accountErrorCode = Self.failureCode(error).map { "\(step)_\($0)" }
    }

    nonisolated static func failureCode(_ error: any Error) -> String? {
        let code: String
        switch error {
        case let failure as RemoteAccountClient.Failure:
            code = "http_\(failure.status)_\(failure.code)"
        case is DecodingError:
            code = "decode"
        default:
            let error = error as NSError
            switch error.domain {
            case "NSURLErrorDomain": code = "url_\(error.code)"
            case NSCocoaErrorDomain where (4097...4099).contains(error.code): code = "xpc_\(error.code)"
            case NSCocoaErrorDomain: code = "cocoa_\(error.code)"
            default: code = "error_\(error.code)"
            }
        }
        return safeCode(code)
    }

    private nonisolated static func safeCode(_ code: String) -> String? {
        code.range(of: #"^[A-Za-z0-9_.\-]{1,48}$"#, options: .regularExpression) != nil ? code : nil
    }

    func signOut() async {
        guard !isSigningIn else { return }
        isSigningIn = true
        defer { isSigningIn = false }
        accountGeneration = UUID()
        setBrowserSignIn(nil)
        accountError = nil
        accountErrorCode = nil
        keep(account: nil)
        await server.setAcceptsLinks(false)
        if let client = accountClient, let token = await withAccountToken({ $0.load() }) {
            if let identity = await loadIdentity(create: false) { try? await client.removeMac(token: token, room: identity.room) }
            try? await client.logout(token: token)
        }
        await withAccountToken { $0.delete() }
        keep(account: nil)
        await server.setAcceptsLinks(false)
    }

    private func withAccountToken<T: Sendable>(_ operation: @escaping @Sendable (any RemoteSecretStoring) -> T) async -> T {
        let accountToken = accountToken
        return await Task.detached { operation(accountToken) }.value
    }

    var relayURL: URL? {
        configuredRelay.flatMap { Self.relayAddress($0.url) }
    }

    var relayAlternateURL: URL? {
        guard relayURL != nil else { return nil }
        return configuredRelay?.alternate.flatMap(Self.relayAddress)
    }

    private var configuredRelay: (url: String, alternate: String?)? {
        if let url = environment[Self.relayURLEnvironmentKey] { return (url, environment[Self.relayAlternateURLEnvironmentKey]) }
        if let url = defaults.string(forKey: Self.relayURLKey) { return (url, defaults.string(forKey: Self.relayAlternateURLKey)) }
        return builtInRelay
    }

    private static func relayAddress(_ text: String) -> URL? {
        guard let url = URL(string: text), let scheme = url.scheme, ["wss", "https", "ws", "http"].contains(scheme) else { return nil }
        return url
    }

    func start() async {
        guard !started else { return }
        started = true
        startup = Task { [self] in
            _ = await loadIdentity(create: false)
            guard started, !Task.isCancelled else { return }
            await server.start()
            guard started, !Task.isCancelled else { return }
            await server.setStatusHandler { [weak self] status in
                Task { @MainActor in self?.receive(status) }
            }
            await server.setHostPresence { DeskPresence.shared.read() }
            DeskPresence.shared.observe { [server] in Task { await server.reviewPresence() } }
            guard started, !Task.isCancelled else { return }
            await reloadDevices()
        }
        await startup?.value
        guard started, !Task.isCancelled else { return }
        if isEnabled {
            activate()
            await activation?.value
        }
        refreshAwake()
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        defaults.set(enabled, forKey: Self.enabledKey)
        if enabled {
            activate()
        } else {
            deactivate(reason: "disabled")
        }
        refreshAwake()
    }

    func setKeepsAwakeOnPower(_ keepsAwake: Bool) {
        guard keepsAwake != keepsAwakeOnPower else { return }
        keepsAwakeOnPower = keepsAwake
        defaults.set(keepsAwake, forKey: Self.keepAwakeKey)
        refreshAwake()
    }

    var isKeepingAwake: Bool { releaseAwake != nil }

    func refreshAwake() {
        let wanted = started && isEnabled && keepsAwakeOnPower
        let holds = wanted && isOnPower()
        if holds, releaseAwake == nil {
            releaseAwake = platform.holdAwake("Remote connections are allowed and this computer stays awake on power")
        } else if !holds, let releaseAwake {
            releaseAwake()
            self.releaseAwake = nil
        }
        if wanted, powerCheck == nil {
            powerCheck = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshAwake() }
            }
        } else if !wanted {
            powerCheck?.invalidate()
            powerCheck = nil
        }
    }

    func setRelayEnabled(_ enabled: Bool) {
        guard enabled != isRelayEnabled else { return }
        isRelayEnabled = enabled
        defaults.set(enabled, forKey: Self.relayEnabledKey)
        guard isEnabled else { return }
        if enabled { startRelay() } else { stopRelay() }
        publishDirectory()
    }

    var reach: Reach {
        let direct: Bool
        var failure: String?
        switch secureState {
        case .ready: direct = true
        case let .failed(message):
            direct = false
            failure = message
        case .starting, .stopped: direct = false
        }
        let relay: RemoteRelayClient.State? = isRelayEnabled && relayURL != nil ? relayState : nil
        return Reach(direct: direct, tailscale: interfaceAddresses.contains { RemoteAddressSelection.isTailscale($0.address) },
                     relay: relay, directFailure: failure, isKeyUnavailable: isKeyUnavailable)
    }

    func startPairing() async {
        let requestID = UUID()
        pairingRequestID = requestID
        await startup?.value
        guard pairingRequestID == requestID, !Task.isCancelled else { return }
        if isEnabled {
            activate()
            await activation?.value
        }
        guard pairingRequestID == requestID, !Task.isCancelled else { return }
        guard let identity = await ensureIdentity(), pairingRequestID == requestID, !Task.isCancelled else { return }
        let ticket = await server.openPairing()
        guard pairingRequestID == requestID, !Task.isCancelled else { return }
        forgetPairedDevice()
        let relay = relayClient?.relayInfo
        pairing = Pairing(expiresAt: ticket.expiresAt, url: RemoteSecurePairingURL(
            macKey: identity.noise.publicKey, secret: ticket.secret, name: macName, hosts: directHosts,
            relayURL: relay?.url, room: relay?.room, alternateRelayURL: relay?.alternate).url)
        lookUpMagicDNSName()
    }

    func cancelPairing() {
        pairingRequestID = nil
        pairing = nil
        Task { await server.cancelPairing() }
    }

    private var permissionSaveError: String?
    var permissionError: String? {
        if !unsafeDeniedPermissions.isEmpty {
            return L10n.string("Permission is off for now. Recovery could not be saved; retry before restarting Yardlet.")
        }
        if !unsavedDeniedPermissions.isEmpty {
            return L10n.string("Permission stays off after restarting. Retry saving the settings.")
        }
        return permissionSaveError
    }
    private(set) var removalError: String?
    private(set) var removingDeviceIDs: Set<String> = []
    private var permissionEdits: [RemotePermissionKey: UUID] = [:]
    private(set) var pendingPermissionValues: [RemotePermissionKey: Bool] = [:]
    private var deactivation: Task<Void, Never>?
    private(set) var updatingDevicePermissions: [String: Set<RemoteDevicePermission>] = [:]
    private(set) var unsavedDeniedPermissions: Set<RemotePermissionKey> = []
    private(set) var unsafeDeniedPermissions: Set<RemotePermissionKey> = []
    var canRetryPermissionChange: Bool { !unsavedDeniedPermissions.isEmpty }

    func retryPermissionChange() async {
        do {
            try await server.retryPermissionRecovery()
            permissionSaveError = nil
        } catch {
            permissionSaveError = L10n.string("Could not save device permissions. Try again.")
        }
        await reloadDevices()
    }

    func setPermission(_ permission: RemoteDevicePermission, allowed: Bool, for device: RemoteDevice) async {
        if pairedDeviceToConfirm == device.id { pairedDeviceToConfirm = nil }
        accessEdits[device.id] = nil
        pendingFullAccess[device.id] = nil
        let key = RemotePermissionKey(deviceID: device.id, permission: permission)
        let edit = UUID()
        permissionEdits[key] = edit
        pendingPermissionValues[key] = allowed
        updatingDevicePermissions[device.id, default: []].insert(permission)
        do {
            try await server.setPermission(permission, allowed: allowed, for: device.id)
            if permissionEdits[key] == edit { permissionSaveError = nil }
        } catch {
            if permissionEdits[key] == edit { permissionSaveError = L10n.string("Could not save device permissions. Try again.") }
        }
        await reloadDevices()
        if permissionEdits[key] == edit {
            permissionEdits[key] = nil
            pendingPermissionValues[key] = nil
            updatingDevicePermissions[device.id]?.remove(permission)
            if updatingDevicePermissions[device.id]?.isEmpty == true { updatingDevicePermissions[device.id] = nil }
        }
    }

    private var accessEdits: [String: UUID] = [:]
    private(set) var pendingFullAccess: [String: Bool] = [:]

    func setFullAccess(_ allowed: Bool, for device: RemoteDevice) async {
        if pairedDeviceToConfirm == device.id { pairedDeviceToConfirm = nil }
        let keys = RemoteDevicePermission.allCases.map { RemotePermissionKey(deviceID: device.id, permission: $0) }
        let edit = UUID()
        accessEdits[device.id] = edit
        pendingFullAccess[device.id] = allowed
        for key in keys {
            permissionEdits[key] = edit
            pendingPermissionValues[key] = allowed
        }
        updatingDevicePermissions[device.id, default: []].formUnion(RemoteDevicePermission.allCases)
        do {
            try await server.setFullAccess(allowed, for: device.id)
            if accessEdits[device.id] == edit { permissionSaveError = nil }
        } catch {
            if accessEdits[device.id] == edit { permissionSaveError = L10n.string("Could not save device permissions. Try again.") }
        }
        await reloadDevices()
        if accessEdits[device.id] == edit {
            accessEdits[device.id] = nil
            pendingFullAccess[device.id] = nil
        }
        for key in keys where permissionEdits[key] == edit {
            permissionEdits[key] = nil
            pendingPermissionValues[key] = nil
            updatingDevicePermissions[device.id]?.remove(key.permission)
        }
        if updatingDevicePermissions[device.id]?.isEmpty == true { updatingDevicePermissions[device.id] = nil }
    }

    func shownPermissions(for device: RemoteDevice) -> RemoteDevicePermissions {
        var shown = device.permissions ?? RemoteDevicePermissions()
        if let full = pendingFullAccess[device.id] { shown = full ? .full : RemoteDevicePermissions() }
        for permission in RemoteDevicePermission.allCases {
            if let value = pendingPermissionValues[RemotePermissionKey(deviceID: device.id, permission: permission)] {
                shown[permission] = value
            }
        }
        return shown
    }

    func confirmPairedAccess(_ id: String, full: Bool) async {
        guard pairedDeviceToConfirm == id else { return }
        pairedDeviceToConfirm = nil
        guard let device = devices.first(where: { $0.id == id }) else { return }
        let tier = shownPermissions(for: device).tier
        guard tier != (full ? .full : .basic) else { return }
        await setFullAccess(full, for: device)
    }

    func remove(_ device: RemoteDevice) async {
        guard removingDeviceIDs.insert(device.id).inserted else { return }
        if pairedDeviceToConfirm == device.id { pairedDeviceToConfirm = nil }
        defer { removingDeviceIDs.remove(device.id) }
        do {
            try await server.revoke(device.id)
            removalError = nil
        } catch {
            removalError = L10n.string("Could not remove this device. It is still paired. Try again.")
        }
        await reloadDevices()
    }

    func answerLink(_ request: RemoteLinkRequest, approve: Bool) async {
        await server.answerLink(request.id, approve: approve)
    }

    func shutdown() async {
        guard started else { return }
        started = false
        startup?.cancel()
        let previousActivation = activation
        activation?.cancel()
        activation = nil
        pairingRequestID = nil
        forgetPairedDevice()
        refreshAwake()
        await previousActivation?.value
        await deactivation?.value
        await server.shutdown(reason: "quitting")
        relayClient?.stop()
        if let secureListener { await Self.stop(secureListener, waitingAtMost: .seconds(1)) }
    }

    private static func stop(_ listener: any RemoteDirectListening, waitingAtMost limit: Duration) async {
        let (ended, end) = AsyncStream<Void>.makeStream()
        Task.detached(priority: .userInitiated) {
            listener.stop()
            end.finish()
        }
        Task.detached {
            try? await Task.sleep(for: limit)
            end.finish()
        }
        for await _ in ended {}
    }

    func reloadDevices() async {
        devices = await server.devicesForSettings().sorted { $0.createdAt < $1.createdAt }
        let recovery = await server.permissionRecoveryState()
        unsavedDeniedPermissions = recovery.unsavedDeniedPermissions
        unsafeDeniedPermissions = recovery.unsafeDeniedPermissions
        refreshAddresses()
    }

    private func ensureIdentity() async -> RemoteIdentity? {
        await loadIdentity(create: true)
    }

    private func loadIdentity(create: Bool) async -> RemoteIdentity? {
        if let identity { return identity }
        let loaded: RemoteIdentity?
        do {
            loaded = try await identityStore.load(create: create)
        } catch {
            if identity == nil, !isKeyUnavailable { isKeyUnavailable = true }
            return identity
        }
        if isKeyUnavailable { isKeyUnavailable = false }
        guard let loaded else { return nil }
        await server.setMacKey(loaded.noise.publicKey)
        identity = loaded
        return loaded
    }

    func retryIfKeysUnread() {
        guard started, isEnabled, identity == nil else { return }
        activate()
    }

    private func activate() {
        refreshAddresses()
        guard activation == nil else { return }
        let previousShutdown = deactivation
        activation = Task {
            await activateWhenReady(after: previousShutdown)
            if !Task.isCancelled, identity == nil { activation = nil }
        }
    }

    private func activateWhenReady(after previousShutdown: Task<Void, Never>?) async {
        await startup?.value
        await previousShutdown?.value
        guard !Task.isCancelled, isEnabled else { return }
        await server.start()
        guard !Task.isCancelled, isEnabled else { return }
        let prepared = await ensureIdentity()
        guard !Task.isCancelled, isEnabled else { return }
        if let identity = prepared {
            if listens, secureListener == nil, let listener = platform.makeListener(server, identity) {
                listener.onStateChange = { [weak self] state in
                    Task { @MainActor in
                        self?.secureState = state
                        self?.publishDirectory()
                    }
                }
                secureListener = listener
                listener.start()
            }
            if isRelayEnabled { startRelay() }
            Task { await refreshAccount() }
        }
        guard stopWatchingNetwork == nil else { return }
        stopWatchingNetwork = platform.watchNetwork { [weak self] in
            Task { @MainActor in self?.networkChanged() }
        }
    }

    private func networkChanged() {
        guard !platform.asksOpenRelay else { return checkReach() }
        refreshAddresses()
        relayClient?.reconnectSoon()
    }

    func checkReach() {
        reachNotices += 1
        guard reachCheck == nil else { return }
        reachCheck = Task { [weak self] in
            for _ in 0..<6 {
                let known = self?.reachNotices
                try? await Task.sleep(for: Self.reachSettling)
                if self?.reachNotices == known { break }
            }
            guard let self else { return }
            reachCheck = nil
            guard started, isEnabled else { return }
            refreshAddresses()
            relayClient?.reconnectSoon(asksOpenRoom: true)
        }
    }

    func computerWoke() {
        refreshAwake()
        checkReach()
    }

    private func forgetPairedDevice() {
        pairingGeneration += 1
        pairedDeviceName = nil
        pairedDeviceToConfirm = nil
        lastPairedDeviceID = nil
    }

    private func deactivate(reason: String) {
        forgetPairedDevice()
        pendingDeactivations += 1
        let previousActivation = activation
        activation?.cancel()
        activation = nil
        pairingRequestID = nil
        stopWatchingNetwork?()
        stopWatchingNetwork = nil
        pairing = nil
        let stopping = secureListener.map { listener in Task.detached(priority: .userInitiated) { listener.stop() } }
        secureListener = nil
        secureState = .stopped
        stopRelay()
        let previous = deactivation
        deactivation = Task {
            await previous?.value
            await previousActivation?.value
            await stopping?.value
            await server.shutdown(reason: reason)
            pendingDeactivations -= 1
            pairingGeneration += 1
        }
    }

    private func startRelay() {
        guard listens, isEnabled, isRelayEnabled, relayClient == nil, let url = relayURL else { return }
        guard let identity else {
            activate()
            return
        }
        let client = RemoteRelayClient(server: server, identity: identity, baseURL: url, alternateURL: relayAlternateURL)
        client.onStateChange = { [weak self] state in
            Task { @MainActor in self?.relayChanged(state) }
        }
        relayClient = client
        client.start()
        Task { await server.setPushSender { await client.push($0) } }
    }

    private func stopRelay() {
        relayClient?.stop()
        relayClient = nil
        relayState = .off
        Task { await server.setPushSender(nil) }
    }

    func refreshAddresses() {
        guard isEnabled else { return }
        interfaceAddresses = interfaces()
        publishDirectory()
        if magicDNSName == nil { lookUpMagicDNSName() }
    }

    var directHosts: [String] {
        guard case let .ready(securePort) = secureState else { return [] }
        let local = interfaceAddresses.filter { $0.family == .ipv4 && RemoteAddressSelection.isPrivateLAN($0.address) }.map(\.address)
        let tailscale4 = interfaceAddresses.filter { $0.family == .ipv4 && RemoteAddressSelection.isTailscale($0.address) }.map(\.address)
        let tailscale6 = interfaceAddresses.filter { $0.family == .ipv6 && RemoteAddressSelection.isTailscale($0.address) }
            .map { "[\($0.address)]" }
        let publicAddresses = platform.advertisesPublicAddresses
            ? interfaceAddresses.filter { RemoteAddressSelection.isPublic($0.address) } : []
        let public4 = publicAddresses.filter { $0.family == .ipv4 }.map(\.address)
        let public6 = publicAddresses.filter { $0.family == .ipv6 }.map { "[\($0.address)]" }
        var hosts = Array(NSOrderedSet(array: local + tailscale4 + public4)) as? [String] ?? []
        if let magicDNSName { hosts.append(magicDNSName) }
        hosts += tailscale6 + public6
        return hosts.map { "\($0):\(securePort)" }
    }

    private func publishDirectory() {
        let direct = directHosts
        let relay = relayClient?.relayInfo
        Task { await server.setDirectory(direct: direct, relay: relay) }
    }

    private func lookUpMagicDNSName() {
        guard magicDNSName == nil, nameLookup == nil,
              let ipv4 = interfaceAddresses.first(where: { $0.family == .ipv4 && RemoteAddressSelection.isTailscale($0.address) })?.address,
              ipv4 != lookedUpAddress
        else { return }
        lookedUpAddress = ipv4
        let resolveName = self.resolveName
        nameLookup = Task {
            let name = await Task.detached(priority: .utility) { resolveName(ipv4) }.value
            nameLookup = nil
            guard let name else { return }
            magicDNSName = name
            publishDirectory()
        }
    }

    private func receive(_ status: RemoteServer.Status) {
        pendingStatus = status
        guard statusTask == nil else { return }
        statusTask = Task { @MainActor [weak self] in
            while let service = self, service.pendingStatus != nil {
                service.pendingStatus = nil
                await service.applyLatestStatus()
            }
            self?.statusTask = nil
        }
    }

    private func applyLatestStatus() async {
        let generation = pairingGeneration
        await reloadDevices()
        let latest = await server.status
        connectedDeviceIDs = latest.connectedDeviceIDs
        connectedPaths = latest.connectedPaths
        linkRequest = latest.linkRequest
        guard started, isEnabled, pendingDeactivations == 0, generation == pairingGeneration else { return }
        if latest.pairing == nil, pairing != nil { pairing = nil }
        guard let id = latest.pairedDeviceID else {
            pairedDeviceName = nil
            pairedDeviceToConfirm = nil
            lastPairedDeviceID = nil
            return
        }
        pairedDeviceName = devices.first { $0.id == id }?.name
        if id != lastPairedDeviceID {
            lastPairedDeviceID = id
            pairedDeviceToConfirm = id
        }
    }
}

private actor RemoteIdentityLoader {
    let store: any RemoteIdentityStoring
    private var identity: RemoteIdentity?
    private var hasLoaded = false

    init(store: any RemoteIdentityStoring) { self.store = store }

    func load(create: Bool) throws -> RemoteIdentity? {
        if let identity { return identity }
        if create {
            identity = try store.loadOrCreate()
        } else if !hasLoaded {
            identity = try store.load()
        }
        hasLoaded = true
        return identity
    }
}

struct RemoteHostPlatform {
    var makeListener: (RemoteServer, RemoteIdentity) -> (any RemoteDirectListening)?
    var watchNetwork: (@escaping @Sendable () -> Void) -> (() -> Void)?
    var interfaces: @Sendable () -> [RemoteInterfaceAddress]
    var resolveName: @Sendable (String) -> String?
    var isOnPower: @MainActor () -> Bool
    var holdAwake: (String) -> (() -> Void)?
    var computerName: () -> String
    var builtInRelay: () -> (url: String, alternate: String?)?
    var advertisesPublicAddresses = false
    var asksOpenRelay = false
    var loadAccount: RemoteAccountClient.Load?
}

extension RemoteHostPlatform {
    static func relay(besides executable: URL?) -> (url: String, alternate: String?)? {
        guard let folder = executable?.deletingLastPathComponent() else { return nil }
        func firstLine(_ name: String) -> String? {
            guard let text = try? String(contentsOf: folder.appending(path: name), encoding: .utf8),
                  let line = text.split(whereSeparator: \.isNewline).first?.trimmingCharacters(in: .whitespaces),
                  !line.isEmpty else { return nil }
            return line
        }
        return firstLine(RemoteControlService.builtInRelayURLKey).map {
            ($0, firstLine(RemoteControlService.builtInRelayAlternateURLKey))
        }
    }
}

protocol RemoteSecretStoring: Sendable {
    func load() -> String?
    func save(_ value: String)
    func delete()
}

final class RemoteMemorySecret: RemoteSecretStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?

    init(_ value: String? = nil) {
        self.value = value
    }

    func load() -> String? { lock.withLock { value } }
    func save(_ value: String) { lock.withLock { self.value = value } }
    func delete() { lock.withLock { value = nil } }
}

private struct BrowserSignIn {
    var state: String
    var pkce: RemoteAccountClient.PKCE
    var identity: RemoteIdentity
    var client: RemoteAccountClient
    var startURL: URL
    var generation: UUID
    var expires: Date
}

extension RemoteAccountClient.Failure: LocalizedError {
    public var errorDescription: String? {
        switch status {
        case 0: L10n.string("Can't reach the Yardlet server")
        case 401: L10n.string("Your Yardlet sign-in has expired. Sign in again.")
        case 500...: L10n.string("The Yardlet server couldn't finish the request. Try again later.")
        default: L10n.string("The Yardlet server couldn't finish the request. Try again.")
        }
    }
}
