import Foundation
import YardletRemote

struct WindowsRemoteIdentityStore: RemoteIdentityStoring {
    let target: String

    static func live() -> Self {
        WindowsRemoteIdentityStore(target: "\(YardletProduct.bundleIdentifier).remote/identity")
    }

    func load() throws -> RemoteIdentity? {
        try WindowsCredential.readOrThrow(target).map(RemoteIdentity.init(stored:))
    }

    func save(_ identity: RemoteIdentity) throws {
        guard WindowsCredential.write(identity.stored, to: target) else { throw CocoaError(.fileWriteUnknown) }
    }
}

struct WindowsRemoteSecret: RemoteSecretStoring {
    let target: String

    static func accountToken() -> Self {
        WindowsRemoteSecret(target: "\(YardletProduct.bundleIdentifier).remote/account")
    }

    func load() -> String? {
        WindowsCredential.read(target).map { String(decoding: $0, as: UTF8.self) }
    }

    func save(_ value: String) {
        WindowsCredential.write(Data(value.utf8), to: target)
    }

    func delete() {
        WindowsCredential.delete(target)
    }
}

#if DEBUG
struct WindowsRemoteCheck {
    static let current = WindowsRemoteCheck(ProcessInfo.processInfo.environment)

    let port: UInt16
    let identity: any RemoteIdentityStoring
    let takesLinks: Bool

    init?(_ environment: [String: String], isInBackground: Bool = QABackground.isOn) {
        guard isInBackground, let file = environment["YARDLET_REMOTE_QA_IDENTITY"], !file.isEmpty,
              let port = environment["YARDLET_REMOTE_QA_PORT"].flatMap(UInt16.init), port != 0 else { return nil }
        self.port = port
        takesLinks = environment["YARDLET_REMOTE_QA_LINKS"] == "1"
        identity = IdentityFile(file: URL(filePath: file))
    }

    var platform: RemoteHostPlatform {
        let port = port
        return RemoteHostPlatform(
            makeListener: { server, identity in
                RemoteWinsockListener(server: server, staticKey: identity.noise, port: port, advertisement: nil, isLoopbackOnly: true)
            },
            watchNetwork: { _ in nil }, interfaces: { [] }, resolveName: { _ in nil }, isOnPower: { false },
            holdAwake: { _ in nil }, computerName: { "Check host" }, builtInRelay: { nil })
    }

    private struct IdentityFile: RemoteIdentityStoring {
        let file: URL

        func load() throws -> RemoteIdentity? { try RemoteIdentity(stored: Data(contentsOf: file)) }

        func save(_ identity: RemoteIdentity) throws { throw CocoaError(.fileWriteNoPermission) }
    }
}
#endif

extension RemoteHostPlatform {
    static var current: RemoteHostPlatform {
        #if DEBUG
        if let check = WindowsRemoteCheck.current { return check.platform }
        #endif
        return RemoteHostPlatform(
            makeListener: { server, identity in
                RemoteWinsockListener(server: server, staticKey: identity.noise, advertisement: .of(identity))
            },
            watchNetwork: { changed in RemoteAddressSelection.watchSystemInterfaces(changed) },
            interfaces: RemoteAddressSelection.systemInterfaces,
            resolveName: RemoteAddressSelection.magicDNSName(for:),
            isOnPower: { WindowsPower.isOnPower },
            holdAwake: { WindowsPower.holdAwake($0) },
            computerName: { ProcessInfo.processInfo.environment["COMPUTERNAME"] ?? "Windows" },
            builtInRelay: { RemoteHostPlatform.relay(besides: Bundle.main.executableURL) },
            asksOpenRelay: true,
            loadAccount: accountLoad)
    }

    private static var accountLoad: RemoteAccountClient.Load? {
        guard let transport = WindowsHTTPTransport.live() else { return nil }
        return { request in try await transport.send(request) }
    }
}

extension RemoteControlService {
    static func live(model: AppModel) -> RemoteControlService {
        let folder = ((try? AppModel.windowsStorageRootURL()) ?? FileManager.default.temporaryDirectory)
            .appending(path: "remote", directoryHint: .isDirectory)
        var identityStore: any RemoteIdentityStoring = WindowsRemoteIdentityStore.live()
        var accountToken: any RemoteSecretStoring = WindowsRemoteSecret.accountToken()
        #if DEBUG
        if let check = WindowsRemoteCheck.current {
            identityStore = check.identity
            accountToken = RemoteMemorySecret()
        }
        #endif
        let service = RemoteControlService(
            bridge: AppModelRemoteBridge(
                model: model, makePreview: WindowsImagePreviews.make,
                browser: RemoteTabBridge.Environment(
                    client: { AppBrowser.isAvailable ? AppBrowser.shared.client : nil }, usesMacEditingCommands: true,
                    commandClick: .control,
                    marksTypedSecrets: {
                        guard let vault = WindowsAgentToolService.shared.vault else { return false }
                        return vault.isAllowedBuild && (vault.isEnabled || vault.isWalletEnabled)
                    })),
            deviceStore: RemoteDeviceStore(fileURL: folder.appending(path: "devices.json")),
            audit: RemoteAuditLog(fileURL: folder.appending(path: "audit.log")),
            identityStore: identityStore,
            accountToken: accountToken,
            openInBrowser: { WindowsBrowser.open($0) },
            appVersion: PrivateFeedbackContext.installedVersion ?? "dev")
        #if DEBUG
        if WindowsRemoteCheck.current?.takesLinks == true { Task { await service.server.setAcceptsLinks(true) } }
        #endif
        return service
    }
}
