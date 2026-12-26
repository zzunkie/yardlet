import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsConnectorIconTests: XCTestCase {
    private final class Site: @unchecked Sendable {
        private let lock = NSLock()
        private var asked = 0
        private var time = Date(timeIntervalSince1970: 1_800_000_000)
        private let answer: Data?

        init(_ answer: Data?) { self.answer = answer }

        var count: Int { lock.withLock { asked } }
        var now: Date { lock.withLock { time } }

        func later(_ interval: TimeInterval) { lock.withLock { time += interval } }

        func fetch() throws -> Data {
            try lock.withLock {
                asked += 1
                guard let answer else { throw CocoaError(.fileReadUnknown) }
                return answer
            }
        }
    }

    private static let picture = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])
    private var root = FileManager.default.temporaryDirectory

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appending(path: "yardlet-icons-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func loader(_ site: Site) -> ConnectorIconLoader<Data> {
        ConnectorIconLoader(files: ConnectorIconFiles(fetch: { _ in try site.fetch() }, directory: root, now: { site.now })) {
            $0.starts(with: [0x89, 0x50, 0x4E, 0x47]) ? $0 : nil
        }
    }

    func testAnIconIsFetchedOnceAndKeptOnDisk() async throws {
        let site = Site(Self.picture)
        let url = try XCTUnwrap(URL(string: "https://linear.app/static/apple-touch-icon.png"))
        let first = loader(site)
        let fetched = await first.picture([url])
        XCTAssertEqual(fetched, Self.picture)
        XCTAssertEqual(first.cached([url]), Self.picture)
        let kept = await loader(site).picture([url])
        XCTAssertEqual(kept, Self.picture)
        XCTAssertEqual(site.count, 1)
    }

    func testWhatIsNoPictureIsAskedForAgainADayLater() async throws {
        let site = Site(Data("<!doctype html>".utf8))
        let url = try XCTUnwrap(URL(string: "https://example.com/icon.png"))
        let inline = try XCTUnwrap(URL(string: "data:image/png;base64," + Self.picture.base64EncodedString()))
        let next = await loader(site).picture([url, inline])
        XCTAssertEqual(next, Self.picture)
        let sameDay = await loader(site).picture([url])
        XCTAssertNil(sameDay)
        XCTAssertEqual(site.count, 1)
        site.later(ConnectorIconFiles.retryAfter + 60)
        _ = await loader(site).picture([url])
        XCTAssertEqual(site.count, 2)
    }

    func testTheLargestPictureOfAnIconFileIsTaken() {
        func entry(_ side: UInt8, size: UInt8, start: UInt8) -> [UInt8] {
            [side, side, 0, 0, 1, 0, 32, 0, size, 0, 0, 0, start, 0, 0, 0]
        }
        let small: [UInt8] = [40, 0, 0, 0, 7], large: [UInt8] = [40, 0, 0, 0, 8, 9]
        let head: [UInt8] = [0, 0, 1, 0, 2, 0]
        let both = Data(head + entry(16, size: 5, start: 38) + entry(48, size: 6, start: 43) + small + large)
        XCTAssertEqual(WindowsIconFile.largestPicture(in: both), Data([0, 0, 1, 0, 1, 0] + entry(48, size: 6, start: 22) + large))

        let picture = [UInt8](Self.picture)
        let whole = Data(head + entry(16, size: 5, start: 38) + entry(0, size: 7, start: 43) + small + picture)
        XCTAssertEqual(WindowsIconFile.largestPicture(in: whole), Self.picture)

        let cut = Data(head + entry(16, size: 5, start: 38) + entry(48, size: 200, start: 43) + small)
        XCTAssertEqual(WindowsIconFile.largestPicture(in: cut), Data([0, 0, 1, 0, 1, 0] + entry(16, size: 5, start: 22) + small))
        XCTAssertEqual(WindowsIconFile.largestPicture(in: Self.picture), Self.picture)
        XCTAssertEqual(WindowsIconFile.largestPicture(in: Data()), Data())
    }

    func testADrawingIsToldFromAPicture() {
        XCTAssertTrue(WindowsIconFile.isDrawing(Data("<?xml version=\"1.0\"?><svg xmlns=\"http://www.w3.org/2000/svg\"/>".utf8)))
        XCTAssertFalse(WindowsIconFile.isDrawing(Self.picture))
    }
}
