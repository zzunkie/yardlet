import Foundation
import XCTest
@testable import NativeHarnessClient
@testable import YardletRemote

final class WindowsHostDiscoveryTests: XCTestCase {
    private final class Found: @unchecked Sendable {
        private let lock = NSLock()
        private var last: [String] = []

        var addresses: [String] { lock.withLock { last } }
        func take(_ addresses: [String]) { lock.withLock { last = addresses } }
    }

    private final class Told: @unchecked Sendable {
        private let lock = NSLock()
        private var times = 0

        var count: Int { lock.withLock { times } }
        func add() { lock.withLock { times += 1 } }
    }

    private static func id() -> String { String(UUID().uuidString.filter { $0 != "-" }.lowercased().prefix(16)) }

    func testAHostOnTheSameNetworkIsFoundByItsOwnID() async throws {
        let id = Self.id(), found = Found(), other = Found()
        let advertisement = RemoteDirectAdvertisement(name: "Yardlet-\(id)", txt: ["v": "1", "id": id])
        let registration = try XCTUnwrap(RemoteDNSServiceRegistration.register(advertisement, port: 47_123))
        defer { registration.remove() }
        let watch = WindowsHostWatch(discoveryID: id) { found.take($0) }
        let stranger = WindowsHostWatch(discoveryID: Self.id()) { other.take($0) }
        watch.start()
        stranger.start()
        defer {
            watch.stop()
            stranger.stop()
        }
        for _ in 0..<100 where found.addresses.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
        try XCTSkipIf(found.addresses.isEmpty && ProcessInfo.processInfo.environment["CI"] != nil, "no multicast on this runner")
        XCTAssertFalse(found.addresses.isEmpty)
        XCTAssertTrue(found.addresses.allSatisfy { $0.hasSuffix(":47123") }, "\(found.addresses.count) addresses")
        XCTAssertTrue(found.addresses.contains { $0.split(separator: ":").first?.hasSuffix(".local") == true })
        for address in found.addresses { XCTAssertNotNil(RemoteHostTarget.directURL(address)) }
        XCTAssertTrue(other.addresses.isEmpty)
    }

    func testStoppingEndsAWatchThatFoundNothing() {
        let found = Found(), watch = WindowsHostWatch(discoveryID: Self.id()) { found.take($0) }
        watch.stop()
        watch.start()
        watch.stop()
        watch.stop()
        XCTAssertTrue(found.addresses.isEmpty)
    }

    func testAQuestionForAnAddressMayBeStoppedWhileItStarts() async throws {
        let open = WindowsServiceResolution.unanswered
        for round in 0..<40 {
            let told = Told()
            let question = WindowsServiceResolution("Yardlet-\(Self.id())._yardlet._tcp.local") { _ in told.add() }
            await withTaskGroup(of: Void.self) { group in
                group.addTask { question.start() }
                group.addTask {
                    for _ in 0..<(round * 20) { await Task.yield() }
                    question.stop()
                }
            }
            XCTAssertFalse(question.isOpen)
            XCTAssertLessThanOrEqual(told.count, 1)
        }
        XCTAssertLessThanOrEqual(WindowsServiceResolution.unanswered, open)
    }

    func testAnAnsweredQuestionIsNotAskedOn() async throws {
        let id = Self.id(), name = "Yardlet-\(id)", told = Told()
        let advertisement = RemoteDirectAdvertisement(name: name, txt: ["v": "1", "id": id])
        let registration = try XCTUnwrap(RemoteDNSServiceRegistration.register(advertisement, port: 47_124))
        defer { registration.remove() }
        let question = WindowsServiceResolution("\(name)._yardlet._tcp.local") { _ in told.add() }
        question.start()
        defer { question.stop() }
        for _ in 0..<100 where told.count == 0 { try await Task.sleep(for: .milliseconds(100)) }
        try XCTSkipIf(told.count == 0 && ProcessInfo.processInfo.environment["CI"] != nil, "no multicast on this runner")
        XCTAssertEqual(told.count, 1)
        for _ in 0..<100 where question.isOpen { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertFalse(question.isOpen)
        XCTAssertEqual(told.count, 1)
    }
}
