import Foundation
import YardletRemote

struct WindowsRemoteIdentityStore: RemoteIdentityStoring {
    let target: String

    static func live() -> Self {
        WindowsRemoteIdentityStore(target: "\(YardletProduct.bundleIdentifier).remote/identity")
    }

    func load() throws -> RemoteIdentity? {
        try WindowsCredential.read(target).map(RemoteIdentity.init(stored:))
    }

    func save(_ identity: RemoteIdentity) throws {
        guard WindowsCredential.write(identity.stored, to: target) else { throw CocoaError(.fileWriteUnknown) }
    }
}

extension RemoteHostPlatform {
    static var current: RemoteHostPlatform {
        RemoteHostPlatform(
            makeListener: { server, identity in
                RemoteWinsockListener(server: server, staticKey: identity.noise, advertisement: .of(identity))
            },
            watchNetwork: { changed in RemoteAddressSelection.watchSystemInterfaces(changed) },
            interfaces: RemoteAddressSelection.systemInterfaces,
            resolveName: RemoteAddressSelection.magicDNSName(for:),
            isOnPower: { false },
            holdAwake: { _ in nil },
            computerName: { ProcessInfo.processInfo.environment["COMPUTERNAME"] ?? "Windows" },
            builtInRelay: { RemoteHostPlatform.relay(besides: Bundle.main.executableURL) })
    }
}

extension RemoteControlService {
    static func live(model: AppModel) -> RemoteControlService {
        let folder = ((try? AppModel.windowsStorageRootURL()) ?? FileManager.default.temporaryDirectory)
            .appending(path: "remote", directoryHint: .isDirectory)
        return RemoteControlService(
            bridge: AppModelRemoteBridge(model: model),
            deviceStore: RemoteDeviceStore(fileURL: folder.appending(path: "devices.json")),
            audit: RemoteAuditLog(fileURL: folder.appending(path: "audit.log")),
            identityStore: WindowsRemoteIdentityStore.live())
    }
}
