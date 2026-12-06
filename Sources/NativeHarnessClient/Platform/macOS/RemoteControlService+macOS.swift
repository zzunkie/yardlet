import Foundation
import Network
import YardletLidSleep
import YardletRemote

extension RemoteHostPlatform {
    static var current: RemoteHostPlatform {
        RemoteHostPlatform(
            makeListener: { server, identity in
                RemoteSecureListener(server: server, staticKey: identity.noise, advertisement: .of(identity))
            },
            watchNetwork: { changed in
                let monitor = NWPathMonitor()
                monitor.pathUpdateHandler = { _ in changed() }
                monitor.start(queue: DispatchQueue(label: "yardlet.remote.paths"))
                return { monitor.cancel() }
            },
            interfaces: RemoteAddressSelection.systemInterfaces,
            resolveName: RemoteAddressSelection.magicDNSName(for:),
            isOnPower: { !PowerSourceWatch.shared.current().onBattery },
            holdAwake: { reason in
                let activity = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled], reason: reason)
                return { ProcessInfo.processInfo.endActivity(activity) }
            },
            computerName: { Host.current().localizedName ?? "Mac" },
            builtInRelay: {
                (Bundle.main.object(forInfoDictionaryKey: RemoteControlService.builtInRelayURLKey) as? String).map {
                    ($0, Bundle.main.object(forInfoDictionaryKey: RemoteControlService.builtInRelayAlternateURLKey) as? String)
                }
            })
    }
}

extension RemoteControlService {
    static func live(model: AppModel) -> RemoteControlService {
        let folder = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: YardletProduct.storageDirectoryName, directoryHint: .isDirectory)
            .appending(path: "remote", directoryHint: .isDirectory)
        return RemoteControlService(
            bridge: AppModelRemoteBridge(model: model, makePreview: RemoteImagePreviewMaker.make, browser: RemoteTabBridge.Environment(
                client: AppModel.macBrowserClient, usesMacEditingCommands: true,
                marksTypedSecrets: {
                    let vault = MacAgentToolService.shared.vault
                    return vault.isAllowedBuild && (vault.isEnabled || vault.isWalletEnabled)
                },
                latestSurface: { MacBrowserHost.shared.latestFrame(of: $0) })),
            deviceStore: RemoteDeviceStore(fileURL: folder.appending(path: "devices.json")),
            audit: RemoteAuditLog(fileURL: folder.appending(path: "audit.log")),
            identityStore: KeychainRemoteIdentityStore.live(),
            accountToken: KeychainRemoteSecret.accountToken(),
            openInBrowser: OutsideBrowser.open)
    }
}
