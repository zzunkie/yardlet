import Foundation
import Glibc
import YardletRemote

extension RemoteHostPlatform {
    static var current: RemoteHostPlatform { linux(reach: .privateNetworks) }

    static func linux(reach: RemoteLinuxListener.Reach) -> RemoteHostPlatform {
        RemoteHostPlatform(
            makeListener: { server, identity in
                RemoteLinuxListener(server: server, staticKey: identity.noise, reach: reach)
            },
            watchNetwork: { changed in RemoteAddressSelection.watchSystemInterfaces(changed) },
            interfaces: RemoteAddressSelection.systemInterfaces,
            resolveName: RemoteAddressSelection.magicDNSName(for:),
            isOnPower: { true },
            holdAwake: { _ in nil },
            computerName: { LinuxHostName.current },
            builtInRelay: { RemoteHostPlatform.relay(besides: Bundle.main.executableURL) },
            advertisesPublicAddresses: reach == .everyAddress)
    }
}

extension RemoteControlService {
    static func live(model: AppModel, name: String? = nil,
                     reach: RemoteLinuxListener.Reach = .privateNetworks) -> RemoteControlService {
        let folder = LinuxHostPaths.remoteFolder()
        return RemoteControlService(
            bridge: AppModelRemoteBridge(model: model),
            deviceStore: RemoteDeviceStore(fileURL: folder.appending(path: "devices.json")),
            audit: RemoteAuditLog(fileURL: folder.appending(path: "audit.log")),
            identityStore: LinuxRemoteIdentityStore.live(folder: folder),
            platform: .linux(reach: reach),
            macName: name,
            appVersion: LinuxHostVersion.current)
    }
}

enum LinuxHostName {
    static var current: String {
        var buffer = [CChar](repeating: 0, count: 256)
        guard gethostname(&buffer, buffer.count - 1) == 0 else { return "Linux" }
        let name = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return name.isEmpty ? "Linux" : name
    }
}

enum LinuxHostVersion {
    static let current: String = {
        guard let folder = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent(),
              let text = try? String(contentsOf: folder.appending(path: "YardletVersion"), encoding: .utf8),
              let line = text.split(whereSeparator: \.isNewline).first?.trimmingCharacters(in: .whitespaces),
              !line.isEmpty else { return "dev" }
        return line
    }()
}
