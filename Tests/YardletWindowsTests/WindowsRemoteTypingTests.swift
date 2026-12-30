import Foundation
import XCTest
import YardletRemote
@testable import NativeHarnessClient

@MainActor
final class WindowsRemoteTypingTests: XCTestCase {
    @MainActor
    private final class Host {
        let model: RemoteHostModel
        var isAway = false
        var holdsOpening = false
        var losesInput = false
        var refusals = 0
        private(set) var input: [String] = []
        private(set) var refused = 0
        private(set) var lost = 0
        private(set) var closed = 0
        private(set) var opening: String?

        init(awayGrace: Duration = .seconds(60)) {
            let saved = RemoteSavedHost(name: "Host", hostKey: Data(repeating: 7, count: 32), direct: [])
            model = RemoteHostModel(host: saved, clientKey: .generate(), hello: RemoteHandshakeHello(name: "Client"), store: nil)
            model.awayGrace = awayGrace
            model.deliver = { [weak self] id, request in await self?.take(id, request) ?? false }
        }

        var typed: String { input.joined() }

        func connect() {
            isAway = false
            model.handle(.state(.connected(.relay, RemoteHandshakeReply(ok: true))))
        }

        func drop() {
            isAway = true
            model.handle(.state(.waiting(retryAt: Date(), reason: "Closed")))
        }

        func open() {
            holdsOpening = false
            guard let opening else { return }
            self.opening = nil
            answerOpening(opening)
        }

        private func answerOpening(_ id: String) {
            var response = RemoteResponse(re: id)
            response.terminalId = "one"
            model.handle(.response(response))
        }

        private func take(_ id: String, _ request: RemoteRequest) -> Bool {
            guard !isAway else { return false }
            var response = RemoteResponse(re: id)
            switch request {
            case .snapshot:
                (response.terminals, response.terminalReattach) = (true, true)
                response.tasks = []
            case .openTerminal:
                if holdsOpening { opening = id } else { answerOpening(id) }
                return true
            case .terminalInput where losesInput:
                lost += 1
                return true
            case let .terminalInput(_, _, data):
                if refusals > 0 {
                    refusals -= 1
                    refused += 1
                    model.handle(.response(.failure(id, RemoteError(.rateLimited))))
                    return true
                }
                input.append(String(decoding: data, as: UTF8.self))
            case .closeTerminal:
                closed += 1
            default:
                break
            }
            model.handle(.response(response))
            return true
        }
    }

    private static func settle(_ done: () -> Bool) async throws {
        for _ in 0..<1_000 where !done() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(done())
    }

    private func shell(on host: Host) async throws -> RemoteTerminalStream {
        host.connect()
        try await Self.settle { host.model.isListCurrent }
        let stream = host.model.terminals.makeStream(taskID: "a")
        stream.start()
        if !host.holdsOpening { try await Self.settle { stream.phase == .running } }
        return stream
    }

    func testManyKeysAtOnceGoTogetherAndInOrder() async throws {
        let host = Host(), stream = try await shell(on: host)
        let words = (0..<400).map { "\($0) " }
        for word in words { stream.send(Data(word.utf8)) }
        try await Self.settle { host.typed.count == words.joined().count }
        XCTAssertEqual(host.typed, words.joined())
        XCTAssertLessThan(host.input.count, 120, "the computer admits 120 requests at once")
        XCTAssertEqual(stream.phase, .running)
        XCTAssertEqual(host.closed, 0)
    }

    func testAKeyThatWasRefusedForHasteGoesAgain() async throws {
        let host = Host(), stream = try await shell(on: host)
        host.refusals = 1
        stream.send(Data("a".utf8))
        try await Self.settle { host.refused == 1 }
        stream.send(Data("b".utf8))
        try await Self.settle { host.typed.count == 2 }
        XCTAssertEqual(host.typed, "ab")
        XCTAssertEqual(stream.phase, .running)
        XCTAssertEqual(host.closed, 0)
    }

    func testWhatIsTypedWhileTheLineIsAwayGoesAfterTheReturn() async throws {
        let host = Host(), stream = try await shell(on: host)
        stream.send(Data("d".utf8))
        try await Self.settle { host.typed == "d" }
        host.drop()
        XCTAssertEqual(stream.phase, .opening)
        stream.send(Data("ir".utf8))
        XCTAssertEqual(host.typed, "d")
        host.connect()
        try await Self.settle { stream.phase == .running && host.typed == "dir" }
        stream.send(Data("\r".utf8))
        try await Self.settle { host.typed == "dir\r" }
        XCTAssertEqual(host.closed, 0)
    }

    func testTheEndOfACommandDoesNotGoWithoutItsBeginning() async throws {
        let host = Host(), stream = try await shell(on: host)
        host.losesInput = true
        stream.send(Data("cd /data && ".utf8))
        try await Self.settle { host.lost == 1 }
        host.drop()
        stream.send(Data("rm -r old\r".utf8))
        host.losesInput = false
        host.holdsOpening = true
        host.connect()
        try await Self.settle { host.opening != nil }
        stream.send(Data("ls\r".utf8))
        host.open()
        try await Self.settle { stream.phase == .running }
        stream.typingPause = .seconds(3_600)
        stream.send(Data("rm -r older\r".utf8))
        stream.send(Data("\u{1B}[<35;4;9M".utf8), isTyped: false)
        stream.typingPause = .zero
        stream.send(Data("pwd".utf8))
        try await Self.settle { !host.input.isEmpty }
        XCTAssertEqual(host.typed, "pwd")
        XCTAssertEqual(host.closed, 0)
    }

    func testWhatWasTypedIsForgottenWhenTheComputerStaysAway() async throws {
        let host = Host(awayGrace: .milliseconds(50)), stream = try await shell(on: host)
        host.drop()
        stream.send(Data("old\r".utf8))
        try await Self.settle { !stream.keepsTyping }
        stream.send(Data("older\r".utf8))
        host.connect()
        try await Self.settle { stream.phase == .running }
        stream.typingPause = .zero
        stream.send(Data("new".utf8))
        try await Self.settle { !host.input.isEmpty }
        XCTAssertEqual(host.typed, "new")
    }

    func testWhatIsTypedBeforeTheComputerAnswersReachesTheNewShell() async throws {
        let host = Host()
        host.holdsOpening = true
        host.connect()
        try await Self.settle { host.model.isListCurrent }
        let stream = host.model.terminals.makeStream(taskID: "a")
        let session = NativeTerminalSession(workspaceURL: RemoteTerminalModel.placeholderFolder(for: "a"),
                                            launch: .userLoginShell(), hosting: RemoteTerminalHosting(stream: stream))
        session.start()
        XCTAssertFalse(session.isRunning)
        session.type(Array("dir\r".utf8))
        await Task.yield()
        XCTAssertEqual(host.typed, "")
        host.open()
        try await Self.settle { session.isRunning && !host.input.isEmpty }
        XCTAssertEqual(host.typed, "dir\r")
        session.end()
    }

    func testAPasteTooLongToKeepTakesWhatIsTypedAroundItAlong() async throws {
        let host = Host()
        host.holdsOpening = true
        let stream = try await shell(on: host)
        stream.typingPause = .seconds(3_600)
        for text in ["echo ", String(repeating: "a", count: RemoteTerminalOutbox.mostWhileOpening), "\r"] { stream.send(Data(text.utf8)) }
        host.open()
        try await Self.settle { stream.phase == .running }
        stream.send(Data("ls\r".utf8))
        stream.typingPause = .zero
        stream.send(Data("dir\r".utf8))
        try await Self.settle { !host.input.isEmpty }
        XCTAssertEqual(host.typed, "dir\r")
    }

    func testAPieceThatComesBackKeepsItsPlace() {
        var outbox = RemoteTerminalOutbox()
        for word in ["ab", "cd", "ef"] { outbox.add(Data(word.utf8)) }
        let first = outbox.take(atMost: 3)
        XCTAssertEqual(first.map { String(decoding: $0.bytes, as: UTF8.self) }, "abc")
        outbox.add(Data("gh".utf8))
        if let first { outbox.giveBack(first) }
        XCTAssertEqual(outbox.count, 8)
        XCTAssertEqual(outbox.take().map { String(decoding: $0.bytes, as: UTF8.self) }, "abcdefgh")
        XCTAssertNil(outbox.take())
    }

    func testThePartsOfALongPasteComeBackInTheirOrder() {
        for order in [[0, 1, 2], [2, 1, 0], [1, 2, 0]] {
            var outbox = RemoteTerminalOutbox()
            outbox.add(Data("abcdefgh".utf8))
            let parts = (0..<3).compactMap { _ in outbox.take(atMost: 3) }
            XCTAssertEqual(parts.map { String(decoding: $0.bytes, as: UTF8.self) }, ["abc", "def", "gh"])
            outbox.add(Data("ij".utf8))
            for index in order { outbox.giveBack(parts[index]) }
            XCTAssertEqual(outbox.take().map { String(decoding: $0.bytes, as: UTF8.self) }, "abcdefghij")
        }
    }
}
