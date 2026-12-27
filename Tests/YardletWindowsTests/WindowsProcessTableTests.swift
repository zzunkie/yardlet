import Foundation
import WinSDK
import XCTest
@testable import NativeHarnessClient

final class WindowsProcessTableTests: XCTestCase {
    private let own = ProcessInfo.processInfo.processIdentifier

    private func child(_ command: String, environment: [String: String] = [:]) throws -> Process {
        let process = Process()
        process.executableURL = URL(filePath: "C:\\Windows\\System32\\cmd.exe")
        process.arguments = ["/d", "/c", command]
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        process.standardOutput = FileHandle.nullDevice
        return process
    }

    func testARunningProcessIsFoundUnderItsParentWithWhatItUses() throws {
        let process = try child("ping -n 20 127.0.0.1")
        try NativeProcessTree.run(process, asAgent: true)
        defer { NativeProcessTree.terminate(process: process) }
        let table = LiveProcessTable(), before = Date().addingTimeInterval(-30), after = Date().addingTimeInterval(30)
        var ping: ProcessTableEntry?
        for _ in 0..<50 where ping == nil {
            Thread.sleep(forTimeInterval: 0.1)
            ping = table.entries().first { $0.parentID == process.processIdentifier && table.name(of: $0.processID)?.uppercased() == "PING" }
        }
        let entries = table.entries()
        let entry = try XCTUnwrap(entries.first { $0.processID == process.processIdentifier })
        XCTAssertEqual(entry.parentID, own)
        let started = Date(timeIntervalSince1970: Double(entry.startMicroseconds) / 1_000_000)
        XCTAssertTrue(started > before && started < after, "\(started)")
        XCTAssertNotNil(ping)
        XCTAssertEqual(table.name(of: process.processIdentifier)?.lowercased(), "cmd")
        XCTAssertGreaterThan(try XCTUnwrap(table.usage(of: process.processIdentifier)).memoryBytes, 0)
        XCTAssertGreaterThan(try XCTUnwrap(table.usage(of: own)).cpuNanoseconds, 0)
        XCTAssertNil(table.usage(of: 3))
        XCTAssertEqual(NativeProcessTree.contained[process.processIdentifier]?.contains(try XCTUnwrap(ping).processID), true)
    }

    func testAProcessComesFromItselfAndFromWhatStartedIt() throws {
        let parent = try XCTUnwrap(LiveProcessTable().entries().first { $0.processID == own }).parentID
        XCTAssertTrue(WindowsProcessAncestry.process(own, descendsFromAnyOf: [own]))
        XCTAssertTrue(WindowsProcessAncestry.process(own, descendsFromAnyOf: [parent]))
        XCTAssertFalse(WindowsProcessAncestry.process(own, descendsFromAnyOf: []))
        XCTAssertFalse(WindowsProcessAncestry.process(parent, descendsFromAnyOf: [own]))
        XCTAssertFalse(WindowsProcessAncestry.process(own, descendsFromAnyOf: [.max]))
    }

    func testAProcessLeftBehindBelongsToTheOneItWasStartedUnder() {
        typealias Found = LiveProcessTable.Found
        let found = [Found(processID: 100, parentID: 4, start: 10), Found(processID: 200, parentID: 150, start: 30),
                     Found(processID: 210, parentID: 200, start: 40), Found(processID: 300, parentID: 210, start: 20),
                     Found(processID: 400, parentID: 160, start: 50), Found(processID: 500, parentID: 170, start: 60)]
        let entries = LiveProcessTable.entries(found, contained: [100: [100, 200, 210], 90: [400]])
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: entries.map { ($0.processID, $0.parentID) }),
                       [100: 0, 200: 100, 210: 200, 300: 0, 400: LiveProcessTable.ended, 500: 0])
    }

    func testOnlyAProcessWhoseStarterEndedIsWorthLookingFor() {
        XCTAssertFalse(LiveProcessTable.holdsLeftBehind([:]))
        XCTAssertFalse(LiveProcessTable.holdsLeftBehind([100: [100, 200], 90: []]))
        XCTAssertTrue(LiveProcessTable.holdsLeftBehind([100: [100, 200], 90: [400]]))
    }

    func testTheVariablesOfAProcessAreRead() throws {
        let process = try child("ping -n 20 127.0.0.1", environment: ["YARDLET_TOOLS_SESSION": "작업=1", "Codex_Thread_Id": "abc"])
        try NativeProcessTree.run(process, asAgent: true)
        defer { NativeProcessTree.terminate(process: process) }
        var read: [String: String] = [:]
        for _ in 0..<50 where read.isEmpty {
            read = LiveProcessTable().environment(["YARDLET_TOOLS_SESSION", "CODEX_THREAD_ID", "NOT_THERE"], of: process.processIdentifier)
            if read.isEmpty { Thread.sleep(forTimeInterval: 0.1) }
        }
        XCTAssertEqual(read, ["YARDLET_TOOLS_SESSION": "작업=1", "CODEX_THREAD_ID": "abc"])
        XCTAssertEqual(LiveProcessTable().environment(["PATH"], of: 3), [:])
    }

    private final class LateTable: ProcessTableReading, @unchecked Sendable {
        var variables: [String: String] = [:]
        var reads = 0

        func entries() -> [ProcessTableEntry] { [] }
        func usage(of processID: Int32) -> ProcessUsageReading? { nil }
        func environment(_ names: Set<String>, of processID: Int32) -> [String: String] {
            reads += 1
            return variables
        }
    }

    func testAProcessThatIsOnlyStartingIsReadAgain() {
        let table = LateTable(), now = Int64(Date().timeIntervalSince1970 * 1_000_000)
        let starting = ProcessTableEntry(processID: 8, parentID: 4, startMicroseconds: now)
        let settled = ProcessTableEntry(processID: 12, parentID: 4, startMicroseconds: now - 60_000_000)
        var cache = ProcessEnvironmentCache()
        XCTAssertEqual(cache.environment(of: starting, table: table), [:])
        XCTAssertEqual(cache.environment(of: settled, table: table), [:])
        table.variables = ["CODEX_THREAD_ID": "abc"]
        XCTAssertEqual(cache.environment(of: starting, table: table), ["CODEX_THREAD_ID": "abc"])
        XCTAssertEqual(cache.environment(of: settled, table: table), [:])
        XCTAssertEqual(cache.environment(of: starting, table: table), ["CODEX_THREAD_ID": "abc"])
        XCTAssertEqual(table.reads, 3)
    }

    func testAnEnvironmentBlockEndsAtItsEmptyVariable() {
        let block = Array("=C:=C:\\work\0A=1\0b=2=3\0\0C=4\0".utf16)
        XCTAssertEqual(LiveProcessTable.environment(["A", "B", "C", "=C:"], in: block), ["A": "1", "B": "2=3", "=C:": "C:\\work"])
        XCTAssertEqual(LiveProcessTable.environment(["A"], in: []), [:])
    }

    func testAListeningPortIsFoundOnlyWhereThisComputerReachesIt() throws {
        var data = WSADATA()
        XCTAssertEqual(WSAStartup(0x0202, &data), 0)
        defer { WSACleanup() }
        XCTAssertEqual(LiveProcessTable().listeningPorts(of: 3), [])
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        XCTAssertNotEqual(listener, INVALID_SOCKET)
        defer { closesocket(listener) }
        var address = sockaddr_in()
        address.sin_family = ADDRESS_FAMILY(AF_INET)
        address.sin_addr.S_un.S_addr = UInt32(0x7F00_0001).bigEndian
        var length = Int32(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, length) == 0 && listen(listener, 1) == 0 && getsockname(listener, $0, &length) == 0
            }
        }
        XCTAssertTrue(bound)
        let port = Int(UInt16(bigEndian: address.sin_port))
        _ = LiveProcessTable().entries()
        XCTAssertTrue(LiveProcessTable().listeningPorts(of: own).contains(port), "A new look at the programs finds a server that just began")
        XCTAssertEqual(LiveProcessTable().listeningPorts(of: 3), [])
    }

    func testReadingTheTableIsCheap() {
        let table = LiveProcessTable(), clock = ContinuousClock()
        _ = table.entries()
        let time = clock.measure { for _ in 0..<10 { _ = table.entries() } }
        print("process table: \(table.entries().count) processes, \(time / 10) a reading")
        XCTAssertLessThan(time, .seconds(2))
    }
}
