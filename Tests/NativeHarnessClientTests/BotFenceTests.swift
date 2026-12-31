import Darwin
import Foundation
import XCTest
@testable import NativeHarnessClient

final class BotFenceTests: XCTestCase {
    func testTheAllowlistTakesOnlyNamedHostsThatLeadToPublicAddresses() {
        let policy = BotEgressPolicy(rules: [BotEgressRule(host: "api.example.com"),
                                             BotEgressRule(host: "*.auth.example.com", ports: [443, 8443])])
        XCTAssertEqual(policy.decide(host: "API.example.com.", port: 443), .allow(reachesLoopback: false))
        XCTAssertEqual(policy.decide(host: "login.auth.example.com", port: 8443), .allow(reachesLoopback: false))
        for (host, port) in [("api.example.com", 80), ("auth.example.com", 443), ("evil.example", 443),
                             ("127.0.0.1", 443), ("[::1]", 443), ("::1", 443), ("2130706433", 443),
                             ("0x7f000001", 443), ("10.0.0.1", 443), ("", 443), ("api.example.com", 0),
                             ("attacker.com\0.auth.example.com", 443), ("1.2.3.4\0.auth.example.com", 443),
                             ("evil%00.auth.example.com", 443), ("-x.auth.example.com", 443), ("é.auth.example.com", 443),
                             ("a b.auth.example.com", 443)] {
            guard case .refuse = policy.decide(host: host, port: port) else { return XCTFail("\(host):\(port) passed") }
        }
        let mapped = [UInt8](repeating: 0, count: 10) + [0xff, 0xff, 127, 0, 0, 1]
        for address: [UInt8] in [[127, 0, 0, 1], [10, 1, 2, 3], [172, 16, 0, 1], [172, 31, 255, 1], [192, 168, 1, 1],
                                 [169, 254, 169, 254], [0, 0, 0, 0], [100, 64, 0, 1], mapped,
                                 [0xfe, 0x80] + [UInt8](repeating: 0, count: 14),
                                 [0xfd, 0x00] + [UInt8](repeating: 0, count: 14),
                                 [UInt8](repeating: 0, count: 15) + [1],
                                 [0x00, 0x64, 0xff, 0x9b] + [UInt8](repeating: 0, count: 8) + [10, 0, 0, 1],
                                 [0x20, 0x02, 127, 0, 0, 1] + [UInt8](repeating: 0, count: 10),
                                 [0x20, 0x01, 0x00, 0x00] + [UInt8](repeating: 0, count: 12),
                                 [0x20, 0x01, 0x0d, 0xb8] + [UInt8](repeating: 0, count: 12),
                                 [0xfe, 0xc0] + [UInt8](repeating: 0, count: 14)] {
            XCTAssertFalse(BotEgressPolicy.permits(resolved: [[93, 184, 216, 34], address], reachesLoopback: false),
                           "\(address)")
        }
        XCTAssertTrue(BotEgressPolicy.permits(resolved: [[93, 184, 216, 34], [0x26, 0x06] + [UInt8](repeating: 1, count: 14)],
                                              reachesLoopback: false))
        XCTAssertTrue(BotEgressPolicy.permits(
            resolved: [[0x00, 0x64, 0xff, 0x9b] + [UInt8](repeating: 0, count: 8) + [93, 184, 216, 34]], reachesLoopback: false))
        XCTAssertTrue(BotEgressPolicy.permits(resolved: [[127, 0, 0, 1]], reachesLoopback: true))
        XCTAssertFalse(BotEgressPolicy.permits(resolved: [[10, 0, 0, 1]], reachesLoopback: true))
        XCTAssertFalse(BotEgressPolicy.permits(resolved: [], reachesLoopback: false))
    }

    func testTheProxyReadsTunnelsAndRewritesPlainRequests() throws {
        let tunnel = try XCTUnwrap(BotEgressRequest.parse(Data("CONNECT api.example.com:443 HTTP/1.1\r\nHost: x\r\n\r\n".utf8)))
        XCTAssertEqual(tunnel, BotEgressRequest(kind: .tunnel, host: "api.example.com", port: 443))
        let plain = try XCTUnwrap(BotEgressRequest.parse(Data(
            "GET http://example.com:8080/a?b=1 HTTP/1.1\r\nHost: example.com:8080\r\nProxy-Connection: keep-alive\r\n\r\n".utf8)))
        XCTAssertEqual(plain.kind, .forward)
        XCTAssertEqual(plain.port, 8080)
        XCTAssertEqual(String(data: plain.forwardedHead, encoding: .utf8),
                       "GET /a?b=1 HTTP/1.1\r\nHost: example.com:8080\r\nConnection: close\r\n\r\n")
        let fronted = try XCTUnwrap(BotEgressRequest.parse(Data(
            "POST http://example.com/ HTTP/1.1\r\nhost: EXAMPLE.com:80\r\nConnection: x-hop\r\nX-Hop: 1\r\nA: b\r\n\r\n".utf8)))
        XCTAssertEqual(String(data: fronted.forwardedHead, encoding: .utf8),
                       "POST / HTTP/1.1\r\nHost: example.com\r\nA: b\r\nConnection: close\r\n\r\n")
        for head in ["GET /local HTTP/1.1\r\n\r\n", "CONNECT example.com HTTP/1.1\r\n\r\n",
                     "GET http://attacker.com%00.auth.example.com/steal HTTP/1.1\r\n\r\n",
                     "CONNECT 1.2.3.4\0.auth.example.com:443 HTTP/1.1\r\n\r\n",
                     "GET http://example.com/ HTTP/1.1\r\nHost: other.example\r\n\r\n",
                     "GET http://example.com/ HTTP/1.1\r\nHost: example.com\r\nHost: example.com\r\n\r\n",
                     "POST http://example.com/ HTTP/1.1\r\nContent-Length: 4\r\nTransfer-Encoding: chunked\r\n\r\n",
                     "GET http://example.com/ HTTP/1.1\r\nA: b\nHost: other.example\r\n\r\n",
                     "GET http://example.com/ HTTP/1.1\r\nBad Name: x\r\n\r\n",
                     "GET http://example.com/ HTTP/1.1\r\nA : x\r\n\r\n",
                     "GET http://example.com/ HTTP/1.\r\n\r\n", "GET http://example.com/ HTTP/2.0\r\n\r\n",
                     "GET ftp://example.com/ HTTP/1.1\r\n\r\n", "GET http://u:p@example.com/ HTTP/1.1\r\n\r\n",
                     "nonsense\r\n\r\n"] {
            XCTAssertNil(BotEgressRequest.parse(Data(head.utf8)), head)
        }
    }

    func testLinuxAndWindowsSayWhatTheyCanDo() throws {
        let missing = BotBubblewrapFence(find: { $0 == "bwrap" ? "/usr/bin/bwrap" : nil })
        guard case let .missing(tools, advice) = missing.availability else { return XCTFail("socat was not missed") }
        XCTAssertEqual(tools, ["socat"])
        XCTAssertTrue(advice.contains("bubblewrap"))
        XCTAssertThrowsError(try missing.fence(request(port: 1)))
        XCTAssertThrowsError(try BotBubblewrapFence(find: { "/usr/bin/" + $0 }).fence(request(port: 70_000)))
        let fence = BotBubblewrapFence(find: { "/usr/bin/" + $0 })
        var linux = request(port: 4321)
        linux.proxySocket = "/run/user/1/yardlet-proxy.sock"
        linux.writable = [.folder("/home/me/.agent"), .namesStartingWith("/home/me/.agent.json")]
        let launch = try fence.fence(linux)
        XCTAssertEqual(launch.executable, "/usr/bin/bwrap")
        XCTAssertEqual(Array(launch.arguments.suffix(9)),
                       ["/bin/sh", "-c", BotBubblewrapFence.bridge, "yardlet-fence", "4321", "/usr/bin/socat",
                        "/run/user/1/yardlet-proxy.sock", "/bin/agent", "--serve"])
        XCTAssertEqual(launch.environment["TMPDIR"], "/tmp/bot")
        for socket in ["/run/a,fork.sock", "/run/a:b.sock", "/run/a\\b.sock"] {
            var bad = linux
            bad.proxySocket = socket
            XCTAssertThrowsError(try fence.fence(bad), socket)
        }
        let arguments = launch.arguments.joined(separator: " ")
        for part in ["--unshare-net", "--ro-bind / /", "--bind-try /work /work", "--bind-try /home/me/.agent /home/me/.agent",
                     "--bind /run/user/1/yardlet-proxy.sock"] {
            XCTAssertTrue(arguments.contains(part), part)
        }
        XCTAssertEqual(launch.environment["HTTPS_PROXY"], "http://127.0.0.1:4321")
        XCTAssertEqual(launch.environment["no_proxy"], "")
        linux.workspace = "/work/../etc"
        XCTAssertThrowsError(try fence.fence(linux))
        let windows = BotFenceWithoutAdmin()
        guard case .unsupported = windows.availability else { return XCTFail("Windows claimed a fence") }
        XCTAssertThrowsError(try windows.fence(request(port: 1)))
    }

    func testTheMacProfileResolvesPathsBeforeCheckingThem() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "yardlet-fence-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let quoted = root.appending(path: "a\"b")
        try FileManager.default.createDirectory(at: quoted, withIntermediateDirectories: true)
        let link = root.appending(path: "plain").path(percentEncoded: false)
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: quoted.path(percentEncoded: false))
        var symlinked = request(port: 4321)
        symlinked.executable = "/bin/sh"
        symlinked.writable = [.namesStartingWith(link + "/state")]
        XCTAssertThrowsError(try MacBotFence().fence(symlinked))
        let missing = "/tmp/yardlet-missing-\(UUID().uuidString)/a/b"
        XCTAssertEqual(MacBotFence.canonical(missing), "/private" + missing)
        var fresh = request(port: 4321)
        fresh.executable = "/bin/sh"
        fresh.writable = [.namesStartingWith(missing)]
        let launch = try MacBotFence().fence(fresh)
        let profile = try XCTUnwrap(launch.arguments.dropFirst().first)
        XCTAssertTrue(profile.contains("^/private/tmp/yardlet-missing-"), profile)
        XCTAssertTrue(profile.contains("(remote tcp \"localhost:4321\")"))
        XCTAssertTrue(profile.contains("(deny appleevent-send)"))
        for service in ["com.apple.dnssd.service", "com.apple.coreservices.appleevents"] {
            XCTAssertTrue(profile.contains(service), service)
        }
        XCTAssertEqual(launch.environment["TMPDIR"], "/tmp/bot")
    }

    func testAFencedAgentAndItsChildrenReachOnlyTheProxyAndWriteOnlyTheirFolders() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "yardlet-fence-\(UUID().uuidString)")
        let workspace = root.appending(path: "work")
        let temporary = root.appending(path: "tmp")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let receiver = try Receiver()
        defer { receiver.stop() }
        let proxy = try BotEgressProxies.start(BotEgressPolicy(rules: [
            BotEgressRule(host: "localhost", ports: [receiver.port], reachesLoopback: true)
        ]))
        let outside = root.appending(path: "outside.txt").path(percentEncoded: false)
        let inside = workspace.appending(path: "inside.txt").path(percentEncoded: false)
        let locked = workspace.appending(path: "locked", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        let lockedFile = locked.appending(path: "rules.json").path(percentEncoded: false)
        let port = receiver.port
        let script = """
        curl -s -m 3 --noproxy '*' http://127.0.0.1:\(port)/direct >/dev/null && echo DIRECT_OK || echo DIRECT_BLOCKED
        /bin/sh -c "curl -s -m 3 --noproxy '*' http://127.0.0.1:\(port)/grandchild >/dev/null" \
            && echo GRANDCHILD_OK || echo GRANDCHILD_BLOCKED
        curl -s -m 5 -o /dev/null -w 'ELSEWHERE:%{http_code}\\n' http://elsewhere.example/steal
        curl -s -m 5 -o /dev/null -w 'TUNNEL_ELSEWHERE:%{http_connect}\\n' https://elsewhere.example/steal
        curl -s -m 5 -o /dev/null -w 'LOOPBACK_ADDRESS:%{http_code}\\n' http://127.0.0.1:\(port)/address
        curl -s -m 5 -o /dev/null -w 'PRIVATE_ADDRESS:%{http_code}\\n' http://10.0.0.1/private
        curl -s -m 5 -w ' ALLOWED:%{http_code}\\n' http://localhost:\(port)/allowed
        curl -s -m 5 -p -o /dev/null -w 'TUNNEL_ALLOWED:%{http_code}\\n' http://localhost:\(port)/tunnel
        (echo x > '\(outside)') 2>/dev/null && echo OUTSIDE_WROTE || echo OUTSIDE_BLOCKED
        echo x > '\(inside)' && echo INSIDE_WROTE
        (echo x > '\(lockedFile)') 2>/dev/null && echo LOCKED_WROTE || echo LOCKED_BLOCKED
        echo x > "$TMPDIR/scratch" && echo TEMPORARY_WROTE
        [ -z "$(/usr/bin/dscacheutil -q host -a name example.com)" ] && echo DNS_BLOCKED || echo DNS_ANSWERED
        """
        let launch = try MacBotFence().fence(BotFenceRequest(
            executable: "/bin/sh", arguments: ["-c", script],
            environment: ["PATH": "/usr/bin:/bin", "HOME": root.path(percentEncoded: false)],
            workspace: workspace.path(percentEncoded: false), temporary: temporary.path(percentEncoded: false),
            proxyPort: proxy.port, locked: [locked.path(percentEncoded: false)]))
        let output = try run(launch)
        for line in ["DIRECT_BLOCKED", "GRANDCHILD_BLOCKED", "ELSEWHERE:403", "TUNNEL_ELSEWHERE:403",
                     "LOOPBACK_ADDRESS:403", "PRIVATE_ADDRESS:403", "hello ALLOWED:200", "TUNNEL_ALLOWED:200",
                     "OUTSIDE_BLOCKED", "INSIDE_WROTE", "LOCKED_BLOCKED", "TEMPORARY_WROTE", "DNS_BLOCKED"] {
            XCTAssertTrue(output.contains(line), "\(line) missing from:\n\(output)")
        }
        XCTAssertEqual(receiver.paths.sorted(), ["/allowed", "/tunnel"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: outside))
        proxy.stop()
        XCTAssertEqual((proxy as? POSIXBotEgressProxy)?.openConnections, 0)
        XCTAssertFalse(Receiver.connects(to: proxy.port), "the proxy kept listening after it stopped")
    }

    private func request(port: Int) -> BotFenceRequest {
        BotFenceRequest(executable: "/bin/agent", arguments: ["--serve"], environment: ["PATH": "/usr/bin"],
                        workspace: "/work", temporary: "/tmp/bot", proxyPort: port)
    }

    private func run(_ launch: BotFencedLaunch) throws -> String {
        let process = Process()
        process.executableURL = URL(filePath: launch.executable)
        process.arguments = launch.arguments
        process.environment = launch.environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}

private final class Receiver: @unchecked Sendable {
    let port: Int
    private let listener: Int32
    private let lock = NSLock()
    private var seen: [String] = []
    private var stopped = false
    private let done = DispatchGroup()

    init() throws {
        (listener, port) = try BotEgressSockets.loopbackListener()
        done.enter()
        Thread { [self] in
            serve()
            done.leave()
        }.start()
    }

    var paths: [String] { lock.withLock { seen } }

    func stop() {
        lock.withLock { stopped = true }
        done.wait()
    }

    static func connects(to port: Int) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(UInt16(port).bigEndian)
        address.sin_addr = in_addr(s_addr: in_addr_t(0x7f00_0001).bigEndian)
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
            }
        }
    }

    private func serve() {
        defer { close(listener) }
        while !lock.withLock({ stopped }) {
            guard BotEgressSockets.waitReadable(listener, milliseconds: 100) else { continue }
            let client = Darwin.accept(listener, nil, nil)
            guard client >= 0 else { continue }
            BotEgressSockets.prepare(client)
            BotEgressSockets.setReceiveTimeout(client, seconds: 5)
            var buffer = Data()
            var chunk = [UInt8](repeating: 0, count: 2_048)
            while BotEgressRequest.headLength(in: buffer) == nil {
                let count = BotEgressSockets.read(client, into: &chunk)
                guard count > 0 else { break }
                buffer.append(contentsOf: chunk[0..<count])
            }
            let line = String(decoding: buffer, as: UTF8.self).split(separator: "\r\n").first ?? ""
            let path = line.split(separator: " ").dropFirst().first.map(String.init) ?? ""
            lock.withLock { seen.append(path) }
            BotEgressSockets.write(Data("HTTP/1.1 200 OK\r\nContent-Length: 5\r\nConnection: close\r\n\r\nhello".utf8),
                                   to: client)
            close(client)
        }
    }
}
