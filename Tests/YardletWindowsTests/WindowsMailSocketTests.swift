import Foundation
import WinSDK
import XCTest
@testable import NativeHarnessClient

final class WindowsMailSocketTests: XCTestCase {
    private struct PlainSockets: MailSocketOpening {
        func open(host: String, port: Int, tls: Bool) async throws -> any MailSocket {
            try await LiveMailSockets().open(host: host, port: port, tls: false)
        }
    }

    func testBytesGoBothWaysUntilTheServerCloses() async throws {
        let server = try LoopbackMailServer { received, reply in
            guard received.count < 200_000 else {
                reply(Data("got \(received.count) \(received.last ?? 0)".utf8))
                return false
            }
            return true
        }
        defer { server.stop() }
        let socket = try await LiveMailSockets().open(host: "127.0.0.1", port: server.port, tls: false)
        defer { socket.close() }
        var message = Data(repeating: 7, count: 200_000)
        message[199_999] = 42
        try await socket.write(message)
        let answer = try await socket.read()
        XCTAssertEqual(String(decoding: answer, as: UTF8.self), "got 200000 42")
        let end = try await socket.read()
        XCTAssertTrue(end.isEmpty)
    }

    func testAnIMAPSignInRunsOverTheSocket() async throws {
        let server = try LoopbackMailServer(greeting: "* OK [CAPABILITY IMAP4rev1 AUTH=PLAIN SASL-IR] ready\r\n") { received, reply in
            guard received.suffix(2) == Data("\r\n".utf8) else { return true }
            let line = String(decoding: received, as: UTF8.self).split(separator: "\r\n").last.map(String.init) ?? ""
            let words = line.split(separator: " ")
            guard words.count > 1 else { return true }
            if words[1] == "LIST" { reply(Data("* LIST (\\HasNoChildren) \"/\" \"INBOX\"\r\n".utf8)) }
            let expected = Data("\0dana\0secret".utf8).base64EncodedString()
            let isRefused = words[1] == "AUTHENTICATE" && words.last.map(String.init) != expected
            reply(Data("\(words[0]) \(isRefused ? "NO wrong" : "OK [CAPABILITY IMAP4rev1] done")\r\n".utf8))
            return true
        }
        defer { server.stop() }
        let client = IMAPClient(opener: PlainSockets(), host: "127.0.0.1", port: server.port, security: .tls,
                                username: "dana", password: "secret")
        try await client.connect()
        let mailboxes = try await client.list()
        XCTAssertEqual(mailboxes.count, 1)
        await client.logout()
    }

    func testAReadEndsWhenTimeIsUpTheSocketClosesOrTheTaskIsCancelled() async throws {
        let server = try LoopbackMailServer(connections: 3) { _, _ in true }
        defer { server.stop() }
        func open(reading: Duration = .seconds(30)) async throws -> WindowsMailSocket {
            let socket = try WindowsMailSocket(host: "localhost", limits: .init(reading: reading))
            try await socket.connect(port: server.port, tls: false)
            return socket
        }
        let slow = try await open(reading: .milliseconds(200))
        await expect(.timedOut) { _ = try await slow.read() }
        slow.close()

        let closing = try await open()
        let pending = Task { try await closing.read() }
        try await Task.sleep(for: .milliseconds(100))
        closing.close()
        await expect(.closed) { _ = try await pending.value }
        await expect(.closed) { try await closing.write(Data("late".utf8)) }

        let cancelled = try await open()
        let reading = Task { try await cancelled.read() }
        try await Task.sleep(for: .milliseconds(100))
        reading.cancel()
        await expect(.closed) { _ = try await reading.value }
    }

    func testAnUnreachableServerSaysWhy() async throws {
        for host in ["a b", "nothing.invalid", ""] {
            do {
                _ = try await LiveMailSockets().open(host: host, port: 993, tls: true)
                XCTFail("\(host) opened")
            } catch let MailSocketFailure.unreachable(reason) {
                XCTAssertFalse(reason.isEmpty)
                XCTAssertFalse(reason.hasPrefix("0x"), reason)
            }
        }
        let server = try LoopbackMailServer { _, _ in true }
        server.stop()
        do {
            _ = try await LiveMailSockets().open(host: "127.0.0.1", port: server.port, tls: false)
            XCTFail("A closed port opened")
        } catch let MailSocketFailure.unreachable(reason) {
            XCTAssertFalse(reason.isEmpty)
        }
    }

    func testRealMailServersAnswerOverTLSForReview() async throws {
        guard ProcessInfo.processInfo.environment["YARDLET_MAIL_SOCKET_QA"] == "1" else {
            throw XCTSkip("Set YARDLET_MAIL_SOCKET_QA=1")
        }
        let imap = try await LiveMailSockets().open(host: "imap.gmail.com", port: 993, tls: true)
        let greeting = try await imap.read()
        XCTAssertTrue(String(decoding: greeting, as: UTF8.self).hasPrefix("* OK"))
        imap.close()

        let smtp = try await LiveMailSockets().open(host: "smtp.gmail.com", port: 587, tls: false)
        _ = try await smtp.read()
        try await smtp.write(Data("EHLO localhost\r\n".utf8))
        _ = try await smtp.read()
        try await smtp.write(Data("STARTTLS\r\n".utf8))
        let ready = try await smtp.read()
        XCTAssertTrue(String(decoding: ready, as: UTF8.self).hasPrefix("220"))
        try await smtp.startTLS()
        try await smtp.write(Data("EHLO localhost\r\n".utf8))
        let hello = try await smtp.read()
        XCTAssertTrue(String(decoding: hello, as: UTF8.self).hasPrefix("250"))
        smtp.close()

        for host in ["expired.badssl.com", "self-signed.badssl.com", "wrong.host.badssl.com", "revoked.badssl.com"] {
            do {
                _ = try await LiveMailSockets().open(host: host, port: 443, tls: true)
                XCTFail("\(host) opened")
            } catch let MailSocketFailure.unreachable(reason) {
                print("\(host): \(reason)")
            }
        }
    }

    func testAServersAnswerCannotTakeAllMemoryOrTheStack() throws {
        let answer = #"* ESEARCH (TAG "A1") ALL 7,1:4294967295,1:4294967295"#
        guard case let .untagged(.search(numbers)) = try IMAPResponse.parse(Array(answer.utf8)) else { return XCTFail(answer) }
        XCTAssertEqual(numbers.count, 1_000_000)
        XCTAssertEqual(numbers.first, 7)
        XCTAssertEqual(numbers.last, .max)
        XCTAssertThrowsError(try IMAPResponse.parse(Array(("* LIST " + String(repeating: "(", count: 100_000)).utf8)))
        let nested = String(repeating: "(", count: 50) + String(repeating: ")", count: 50)
        XCTAssertNoThrow(try IMAPResponse.parse(Array("* LIST \(nested) \"/\" INBOX".utf8)))
        let twice = "* ESEARCH ALL 1:4294967295 ALL 1:4294967295"
        guard case let .untagged(.search(most)) = try IMAPResponse.parse(Array(twice.utf8)) else { return XCTFail(twice) }
        XCTAssertEqual(most.count, 1_000_000)
    }

    func testAMessageOfManyPartsInsideEachOtherLeavesTheOthersReadable() throws {
        let deep = String(repeating: "(", count: 400) + #""TEXT" {2}"# + "\r\n)( NIL" + String(repeating: #" "MIXED")"#, count: 400)
        for structure in [deep, #"("TEXT" "PLAIN" NIL NIL NIL "7BIT" 5 1)"#] {
            let answer = "* 3 FETCH (UID 9 BODYSTRUCTURE \(structure) FLAGS (\\Seen))"
            guard case let .untagged(.fetch(fetch)) = try IMAPResponse.parse(Array(answer.utf8)) else { return XCTFail(answer) }
            XCTAssertEqual(fetch.uid, 9)
            XCTAssertEqual(fetch.flags, ["\\Seen"])
            XCTAssertNotNil(fetch.bodyStructure)
        }
    }

    func testAFolderMayClaimAnyNumberOfMessages() throws {
        for (number, count) in [("7", 7), ("4294967296", 4_294_967_295), ("18446744073709551615", 4_294_967_295)] {
            guard case let .untagged(.exists(exists)) = try IMAPResponse.parse(Array("* \(number) EXISTS".utf8)) else {
                return XCTFail(number)
            }
            XCTAssertEqual(exists, count)
        }
    }

    func testWordsTypedWhileAnAccountConnectsStay() {
        let sent = MailAccountDraft(address: "dana@example.org", password: "one", chosenPreset: "naver")
        var same = sent
        same.clear(sent)
        XCTAssertEqual(same, MailAccountDraft())
        var next = sent
        next.address = "lee@example.org"
        next.clear(sent)
        XCTAssertEqual(next, MailAccountDraft(address: "lee@example.org", chosenPreset: "naver"))
        next.password = "two"
        next.clear(sent)
        XCTAssertEqual(next.password, "two")
    }

    func testTheMailPageReadsTheServiceFromTheAddress() throws {
        var draft = MailAccountDraft()
        XCTAssertNil(draft.presetID)
        XCTAssertFalse(draft.isComplete)
        draft.address = " dana@naver.com "
        XCTAssertEqual(draft.presetID, "naver")
        XCTAssertFalse(draft.isComplete)
        draft.password = "app password"
        XCTAssertTrue(draft.isComplete)
        XCTAssertEqual(draft.settings?.imapHost, "imap.naver.com")
        XCTAssertEqual(draft.appPasswordStep, .mailService2)
        draft.address = "dana@googlemail.com"
        XCTAssertEqual(draft.normalizedPassword, "apppassword")
        draft.address = "dana@outlook.com"
        XCTAssertNil(draft.presetID)
        XCTAssertEqual(draft.serviceOfItsOwn, .outlookMail)
        XCTAssertFalse(draft.isComplete)
        draft.address = "dana@example.org"
        XCTAssertTrue(draft.isOther)
        XCTAssertFalse(draft.isComplete)
        draft.custom.imapHost = "imap.example.org"
        draft.custom.smtpHost = "smtp.example.org"
        XCTAssertEqual(draft.settings?.smtpUsername, "dana@example.org")
        XCTAssertTrue(draft.isComplete)
        draft.custom.smtpPort = 0
        XCTAssertFalse(draft.isComplete)
        let bridge = try XCTUnwrap(MailServerPreset.preset(id: "proton-bridge"))
        XCTAssertTrue(bridge.steps.contains { $0.text.contains("Trusted Root") })
    }

    private func expect(_ failure: MailSocketFailure, _ work: () async throws -> Void) async {
        do {
            try await work()
            XCTFail("It did not end")
        } catch {
            XCTAssertEqual(error as? MailSocketFailure, failure)
        }
    }
}

private final class LoopbackMailServer: @unchecked Sendable {
    typealias Handler = @Sendable (Data, (Data) -> Void) -> Bool

    struct Failure: Error {
        var step: String
    }

    let port: Int
    private let listener: SOCKET
    private let lock = NSLock()
    private let serving = DispatchGroup()
    private var accepted: [SOCKET] = []

    init(connections: Int = 1, greeting: String = "", handler: @escaping Handler) throws {
        var data = WSADATA()
        guard WSAStartup(0x0202, &data) == 0 else { throw Failure(step: "WSAStartup") }
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        self.listener = listener
        var address = sockaddr_in()
        address.sin_family = ADDRESS_FAMILY(AF_INET)
        address.sin_addr.S_un.S_addr = UInt32(0x7F00_0001).bigEndian
        var size = Int32(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, size) == 0 && listen(listener, 4) == 0 && getsockname(listener, $0, &size) == 0
            }
        }
        guard bound else { throw Failure(step: "listen") }
        port = Int(UInt16(bigEndian: address.sin_port))
        for _ in 0..<connections {
            serving.enter()
            Thread.detachNewThread { [self] in
                serve(Data(greeting.utf8), handler)
                serving.leave()
            }
        }
    }

    func stop() {
        closesocket(listener)
        lock.withLock { for client in accepted { _ = shutdown(client, SD_BOTH) } }
        XCTAssertEqual(serving.wait(timeout: .now() + 5), .success)
    }

    private func serve(_ greeting: Data, _ handler: Handler) {
        let client = accept(listener, nil, nil)
        guard client != INVALID_SOCKET else { return }
        lock.withLock { accepted.append(client) }
        defer {
            lock.withLock {
                accepted.removeAll { $0 == client }
                closesocket(client)
            }
        }
        func reply(_ data: Data) {
            _ = data.withUnsafeBytes { WinSDK.send(client, $0.bindMemory(to: CChar.self).baseAddress, Int32(data.count), 0) }
        }
        if !greeting.isEmpty { reply(greeting) }
        var received = Data()
        var buffer = [CChar](repeating: 0, count: 64 * 1024)
        while true {
            let count = recv(client, &buffer, Int32(buffer.count), 0)
            guard count > 0 else { return }
            received += buffer[..<Int(count)].map { UInt8(bitPattern: $0) }
            guard handler(received, reply) else {
                shutdown(client, SD_SEND)
                return
            }
        }
    }
}
