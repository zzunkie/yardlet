import WindowsFoundation
import XCTest
@testable import NativeHarnessClient

final class WindowsHelloTests: XCTestCase {
    func testAskingWhetherWindowsHelloIsSetUpNeedsNothingOfTheThread() async {
        let answers = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<4 { group.addTask { await WindowsHelloKey.isSupported() } }
            return await group.reduce(into: Set<Bool>()) { $0.insert($1) }
        }
        XCTAssertEqual(answers.count, 1)
    }

    func testTheQuestionCanBelongToAWindow() throws {
        XCTAssertTrue(WindowsHelloQuestion.usesCOM)
        guard let verifier: WindowsFoundation.IInspectable = try? RoGetActivationFactory(WindowsHelloQuestion.name) else {
            throw XCTSkip("This Windows has no Windows Hello")
        }
        let owned: WindowsHelloQuestion.Verifier? = try? verifier.QueryInterface()
        XCTAssertNotNil(owned)
    }

    func testTheKeysQuestionCanBelongToAWindowSinceWindows1124H2() throws {
        XCTAssertTrue(WindowsHelloQuestion.usesCOM)
        guard ProcessInfo.processInfo.isOperatingSystemAtLeast(.init(majorVersion: 10, minorVersion: 0, patchVersion: 26_100)),
              let manager: WindowsFoundation.IInspectable = try? RoGetActivationFactory(WindowsHelloWindow.manager) else {
            throw XCTSkip("This Windows takes no window for the key's question")
        }
        let creator: WindowsHelloWindow.Creator? = try? manager.QueryInterface()
        XCTAssertNotNil(creator)
    }
}
