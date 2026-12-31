import XCTest
@testable import NativeHarnessClient

final class LineDelimitedProcessChannelTests: XCTestCase {
    private typealias Event = LineDelimitedProcessChannel.Event

    func testALineWrittenJustBeforeTheProcessExitsIsDeliveredBeforeItsExit() async throws {
        let lines = 2_000
        let executable = try script("""
        #!/bin/sh
        i=0
        while [ $i -lt \(lines) ]; do
          printf '%s\\n' '{"index":'$i'}'
          i=$((i + 1))
        done
        printf '%s\\n' 'discarded: more than the limit keeps' 'fatal: gave up' >&2
        printf '%s\\n' '{"last":true}'
        exit 3
        """)
        defer { try? FileManager.default.removeItem(at: executable.deletingLastPathComponent()) }
        let channel = try LineDelimitedProcessChannel(.init(executableURL: executable), stderrLimit: 15,
                                                      drainGrace: testWaitLimit)

        var events: [Event] = []
        for await event in channel.events { events.append(event) }

        XCTAssertEqual(events.count, lines + 2)
        XCTAssertEqual(events.prefix(lines).map(Self.text), (0..<lines).map { #"{"index":\#($0)}"# })
        XCTAssertEqual(events.dropLast().last, .line(Data(#"{"last":true}"#.utf8)))
        XCTAssertEqual(events.last, .exited(code: 3, stderr: "fatal: gave up"))
        XCTAssertFalse(channel.isRunning)
        XCTAssertEqual(channel.exitCode, 3)
    }

    func testAnErrorLineIsReadWhileTheProgramRuns() async throws {
        let executable = try script(#"""
        #!/bin/sh
        printf 'Ignoring 2 permissions.allow entries from .claude/settings.json: this workspace has ' >&2
        sleep 0.05
        printf 'not been trusted. Run Claude Code interactively here once\n' >&2
        IFS= read -r request
        exit 3
        """#)
        defer { try? FileManager.default.removeItem(at: executable.deletingLastPathComponent()) }
        let told = expectation(description: "the line")
        let channel = try LineDelimitedProcessChannel(
            .init(executableURL: executable), stderrLimit: 1_024, drainGrace: testWaitLimit,
            onErrorLine: { if ClaudeFolderTrust.skipsAllowRules($0) { told.fulfill() } })
        await fulfillment(of: [told], timeout: 30)
        XCTAssertTrue(channel.isRunning)
        try channel.write(Data("go\n".utf8))
        var end: Event?
        for await event in channel.events { end = event }
        guard case let .exited(code, words)? = end else { return XCTFail("No end") }
        XCTAssertEqual(code, 3)
        XCTAssertTrue(words.contains("this workspace has not been trusted"))
    }

    func testLinesArriveWholeHoweverTheWritesCutThem() async throws {
        let executable = try script(#"""
        #!/bin/sh
        IFS= read -r request
        printf '{"echo":'
        sleep 0.05
        printf '%s}\n\n{"crlf":true}\r' "$request"
        sleep 0.05
        printf '\n{"third":3}\n{"fourth":4}\n'
        """#)
        defer { try? FileManager.default.removeItem(at: executable.deletingLastPathComponent()) }
        let channel = try LineDelimitedProcessChannel(.init(executableURL: executable), stderrLimit: 1_024,
                                                      drainGrace: testWaitLimit)
        try channel.write(Data("7\n".utf8))

        var events: [Event] = []
        for await event in channel.events { events.append(event) }

        XCTAssertEqual(events.dropLast().map(Self.text),
                       [#"{"echo":7}"#, #"{"crlf":true}"#, #"{"third":3}"#, #"{"fourth":4}"#])
        XCTAssertEqual(events.last, .exited(code: 0, stderr: ""))
    }

    func testAChildHoldingThePipesOpenDelaysTheExitOnlyForTheGrace() async throws {
        let executable = try script(#"""
        #!/bin/sh
        (
          while [ ! -e "$0.exit-read" ]; do sleep 0.05; done
          printf '%s\n' 'noise from the child' >&2
          touch "$0.noise"
          exec sleep 60
        ) &
        printf '%s' $! > "$0.child"
        printf '%s\n' 'fatal: gave up' >&2
        printf '%s\n' '{"last":true}'
        exit 4
        """#)
        defer {
            if let child = try? String(contentsOf: URL(filePath: executable.path + ".child"), encoding: .utf8),
               let pid = pid_t(child) {
                kill(pid, SIGKILL)
            }
            try? FileManager.default.removeItem(at: executable.deletingLastPathComponent())
        }
        let start = ContinuousClock.now
        let channel = try LineDelimitedProcessChannel(.init(executableURL: executable), stderrLimit: 1_024,
                                                      drainGrace: .milliseconds(500))

        var events: [Event] = []
        for await event in channel.events { events.append(event) }

        XCTAssertEqual(events, [.line(Data(#"{"last":true}"#.utf8)), .exited(code: 4, stderr: "fatal: gave up")])
        XCTAssertLessThan(ContinuousClock.now - start, testWaitLimit, "The exit waited for the child's pipes")

        FileManager.default.createFile(atPath: executable.path + ".exit-read", contents: nil)
        try await waitUntil { FileManager.default.fileExists(atPath: executable.path + ".noise") }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(channel.stderrText, "fatal: gave up")
    }

    func testALineLongerThanTheLimitArrivesCutAndTheLinesAfterItWhole() async throws {
        let executable = try script(#"""
        #!/bin/sh
        printf '%*s\r' 128 '' | tr ' ' w
        sleep 0.1
        printf '\n'
        printf '%*s' 300 '' | tr ' ' x
        IFS= read -r go
        printf '%*s\n{"after":1}\n' 300 '' | tr ' ' y
        printf '%*s\n{"last":2}\n' 200 '' | tr ' ' z
        """#)
        defer { try? FileManager.default.removeItem(at: executable.deletingLastPathComponent()) }
        let channel = try LineDelimitedProcessChannel(.init(executableURL: executable), stderrLimit: 1_024,
                                                      lineLimit: 128, drainGrace: testWaitLimit)
        let received = Received()
        let events = channel.events
        let reading = Task {
            for await event in events { await received.add(event) }
        }

        try await waitUntil { await received.events.count == 2 }
        try channel.write(Data("go\n".utf8))
        await reading.value

        let cut = { (byte: Character) in Event.line(Data(String(repeating: byte, count: 129).utf8)) }
        let all = await received.events
        XCTAssertEqual(all, [.line(Data(String(repeating: "w", count: 128).utf8)), cut("x"),
                             .line(Data(#"{"after":1}"#.utf8)), cut("z"),
                             .line(Data(#"{"last":2}"#.utf8)), .exited(code: 0, stderr: "")])
    }

    func testAProgramThatNeverReadsCanStillBeStopped() async throws {
        let executable = try script("#!/bin/sh\nexec sleep 60\n")
        defer { try? FileManager.default.removeItem(at: executable.deletingLastPathComponent()) }
        weak var left: LineDelimitedProcessChannel?
        func run() throws {
            let channel = try LineDelimitedProcessChannel(.init(executableURL: executable), stderrLimit: 64, waitingLimit: 1_024)
            left = channel
            try channel.write(Data(repeating: 65, count: 1 << 20))
            XCTAssertThrowsError(try channel.write(Data("too much waits\n".utf8)))
            channel.stop()
            XCTAssertFalse(channel.isRunning)
            XCTAssertThrowsError(try channel.write(Data("late\n".utf8)))
        }
        try run()
        try await waitUntil { left == nil }
    }

    private actor Received {
        private(set) var events: [Event] = []

        func add(_ event: Event) {
            events.append(event)
        }
    }

    private static func text(_ event: Event) -> String {
        guard case let .line(line) = event else { return "\(event)" }
        return String(decoding: line, as: UTF8.self)
    }

    private func script(_ text: String) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "yardlet-channel-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let executable = root.appending(path: "fake-cli")
        try Data(text.utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        return executable
    }
}
