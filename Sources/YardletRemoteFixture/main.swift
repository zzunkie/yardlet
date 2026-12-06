import Crypto
import Foundation
#if os(Windows)
import CRT
#endif
import YardletRemote
import YardletRemoteFixtureSupport

#if os(Windows)
setvbuf(stdout, nil, _IONBF, 0)
#elseif os(Linux)
if let standardOutput = dlsym(nil, "stdout")?.assumingMemoryBound(to: UnsafeMutablePointer<FILE>?.self).pointee {
    setvbuf(standardOutput, nil, _IOLBF, 0)
}
#else
setvbuf(stdout, nil, _IOLBF, 0)
#endif
let arguments = CommandLine.arguments.dropFirst()
func value(after flag: String) -> String? {
    guard let index = arguments.firstIndex(of: flag), arguments.index(after: index) < arguments.endIndex else { return nil }
    return arguments[arguments.index(after: index)]
}
if arguments.contains("--help") || arguments.contains("-h") {
    print("usage: yardlet-remote-fixture [--single-use-pairing] [--secure-port PORT] [--host HOST:PORT]… "
          + "[--relay URL] [--relay-public URL] [--approve-links] [--signed-out HARNESS]…\n"
          + "       yardlet-remote-fixture --pair LINK (--task TITLE | --new-chat HARNESS) --send TEXT")
    exit(0)
}
if let link = value(after: "--pair") {
    exit(await FixturePhone.run(link: link, task: value(after: "--task") ?? "", newChat: value(after: "--new-chat"),
                                message: value(after: "--send") ?? ""))
}
let singleUse = arguments.contains("--single-use-pairing")
#if canImport(Network)
nonisolated(unsafe) var retainedSecure: RemoteSecureListener?
#endif
nonisolated(unsafe) var retainedRelay: RemoteRelayClient?

let folder = FileManager.default.temporaryDirectory
    .appending(path: "yardlet-remote-fixture-\(ProcessInfo.processInfo.processIdentifier)", directoryHint: .isDirectory)
try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

func fixtureKey(_ label: String) -> Data { Data(SHA256.hash(data: Data(label.utf8))) }
let identity = try RemoteIdentity(noisePrivateKey: fixtureKey("yardlet-fixture-noise"),
                                  relayPrivateKey: fixtureKey("yardlet-fixture-relay"))

func values(after flag: String) -> [String] {
    arguments.indices.filter { arguments[$0] == flag }.compactMap { index in
        let next = arguments.index(after: index)
        return next < arguments.endIndex ? arguments[next] : nil
    }
}
let bridge = RemoteFixtureBridge(filesFolder: folder.appending(path: "files", directoryHint: .isDirectory),
                                 signedOut: Set(values(after: "--signed-out")))
var configuration = RemoteServer.Configuration(server: RemoteServerInfo(name: "Yardlet fixture", appVersion: "fixture"),
                                               macKey: identity.noise.publicKey)
configuration.uploadDirectory = folder.appending(path: "uploads", directoryHint: .isDirectory)
let server = RemoteServer(
    configuration: configuration,
    bridge: bridge,
    devices: RemoteDeviceStore(fileURL: nil),
    audit: RemoteAuditLog(fileURL: folder.appending(path: "audit.log"))
)
await server.start()
let lifetime: TimeInterval = singleUse ? RemotePairingTicket.lifetime : 10 * 365 * 24 * 3600
let pairingSecret = fixtureKey("yardlet-fixture-pairing")
await server.openPairing(secret: pairingSecret, lifetime: lifetime, isSingleUse: singleUse)

print("Audit log: \(folder.appending(path: "audit.log").path)")
print("Task files: \(bridge.filesFolder.path)")
do {
    var boundSecure: UInt16?
    #if canImport(Network)
    let securePort = value(after: "--secure-port").flatMap(UInt16.init) ?? RemoteProtocol.securePort
    let secure = RemoteSecureListener(server: server, staticKey: identity.noise, port: securePort, advertisement: nil,
                                      loopbackOnly: true)
    let (secureReady, announceSecure) = AsyncStream<RemoteSecureListener.State>.makeStream()
    secure.onStateChange = { announceSecure.yield($0) }
    secure.start()
    for await state in secureReady {
        if case let .ready(port) = state {
            boundSecure = port
            break
        }
        if case let .failed(message) = state {
            FileHandle.standardError.write(Data("Could not listen on 127.0.0.1:\(securePort): \(message)\n".utf8))
            exit(1)
        }
    }
    retainedSecure = secure
    #endif
    var hosts = values(after: "--host")
    if hosts.isEmpty, let boundSecure { hosts = ["10.0.2.2:\(boundSecure)", "127.0.0.1:\(boundSecure)"] }
    var relayInfo: RemoteHandshakeReply.Relay?
    if let relay = value(after: "--relay").flatMap(URL.init(string:)) {
        let client = RemoteRelayClient(server: server, identity: identity, baseURL: relay)
        client.onStateChange = { print("Relay: \($0)") }
        client.start()
        await server.setPushSender { await client.push($0) }
        relayInfo = RemoteHandshakeReply.Relay(url: value(after: "--relay-public") ?? relay.absoluteString, room: identity.room)
        retainedRelay = client
    }
    if boundSecure == nil, relayInfo == nil {
        FileHandle.standardError.write(Data("This platform has no listener for the fixture; give it --relay.\n".utf8))
        exit(1)
    }
    await server.setDirectory(direct: hosts, relay: relayInfo)
    if arguments.contains("--approve-links") {
        await server.setAcceptsLinks(true)
        await server.setStatusHandler { status in
            guard let request = status.linkRequest else { return }
            Task {
                try? await Task.sleep(for: .seconds(3))
                print("Approving the link request from \(request.name) (\(request.code))")
                await server.answerLink(request.id, approve: true)
            }
        }
    }
    let secureURL = RemoteSecurePairingURL(macKey: identity.noise.publicKey, secret: pairingSecret, name: "Yardlet fixture",
                                           hosts: hosts, relayURL: relayInfo?.url, room: relayInfo?.room).url
    if let boundSecure {
        print("Listening on ws://127.0.0.1:\(boundSecure)/  (Noise IK, binary frames; Android emulator: 10.0.2.2)")
    }
    print("Pairing URL\(singleUse ? " (single use, 5 minutes)" : " (reusable)"): \(secureURL?.absoluteString ?? "-")")
    print("Room: \(identity.room)")
}
signal(SIGINT) { _ in
    print("\nStopped.")
    exit(0)
}
while true {
    try? await Task.sleep(for: .seconds(3600))
}
