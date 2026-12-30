import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsNetworkWatchTests: XCTestCase {
    func testWhetherTheNetworkIsThereIsToldOnceAtTheStart() async throws {
        let watch = NetworkWatch()
        var told: [Bool] = []
        watch.start { told.append($0) }
        watch.start { _ in XCTFail("a second start watches nothing") }
        for _ in 0..<100 where told.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(told, [NetworkWatch.hasRouteOut()])
        watch.stop()
        watch.start { told.append($0) }
        for _ in 0..<100 where told.count == 1 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(told.count, 2)
        watch.stop()
    }

    func testAServiceBehindAProxyThatFindsNamesItselfIsReached() async {
        for (environment, known, isReached) in [
            ([:], ["service.test"], true), ([:], ["proxy.test"], false),
            (["HTTPS_PROXY": "http://name:key@proxy.test:7890"], ["proxy.test"], true), (["all_proxy": "proxy.test:1080"], ["proxy.test"], true),
            (["HTTPS_PROXY": "http://proxy.test:7890"], [], false), (["HTTP_PROXY": "http://proxy.test:7890"], ["proxy.test"], false)
        ] as [([String: String], [String], Bool)] {
            let found = await NetworkWatch.reaches("service.test", environment: environment) { known.contains($0) }
            XCTAssertEqual(found, isReached, "\(environment) \(known)")
        }
    }
}
