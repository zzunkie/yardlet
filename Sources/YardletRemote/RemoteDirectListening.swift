import Foundation

public protocol RemoteDirectListening: AnyObject, Sendable {
    var onStateChange: (@Sendable (RemoteDirectListenerState) -> Void)? { get set }
    func start()
    func stop()
}

public enum RemoteDirectListenerState: Equatable, Sendable {
    case stopped
    case starting
    case ready(port: UInt16)
    case failed(String)
}

public struct RemoteDirectAdvertisement: Equatable, Sendable {
    public var name: String
    public var txt: [String: String]

    public init(name: String, txt: [String: String]) {
        self.name = name
        self.txt = txt
    }

    public static func of(_ identity: RemoteIdentity) -> RemoteDirectAdvertisement {
        RemoteDirectAdvertisement(name: "Yardlet-\(identity.discoveryID)", txt: ["v": String(RemoteProtocol.secureVersion),
                                                                                "id": identity.discoveryID])
    }
}
