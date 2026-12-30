import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsRuntimePackageTests: XCTestCase {
    private typealias Package = WindowsAppRuntimeDeployment.Package

    private func isSatisfied(_ name: String, by architecture: String, version: String = "2.1.0.0") throws -> Bool {
        let carried = try XCTUnwrap(Package(file: "a.msix", fullName: "\(name)_2.1.0.0_x64__8wekyb3d8bbwe"))
        return carried.isSatisfied(by: "\(name)_\(version)_\(architecture)__8wekyb3d8bbwe")
    }

    func testAnArm64SingletonIsEnoughButAnArm64FrameworkIsNot() throws {
        for name in ["MicrosoftCorporationII.WinAppRuntime.Singleton", "MicrosoftCorporationII.WinAppRuntime.Main.2"] {
            XCTAssertTrue(try isSatisfied(name, by: "arm64"), name)
            XCTAssertTrue(try isSatisfied(name, by: "x64", version: "2.2.0.0"), name)
            XCTAssertFalse(try isSatisfied(name, by: "arm64", version: "2.0.9.0"), name)
        }
        for name in ["Microsoft.WindowsAppRuntime.2", "Microsoft.WinAppRuntime.DDLM.2.1.0.0-x6"] {
            XCTAssertFalse(try isSatisfied(name, by: "arm64"), name)
            XCTAssertTrue(try isSatisfied(name, by: "x64"), name)
        }
        XCTAssertTrue(try isSatisfied("Microsoft.WindowsAppRuntime.2", by: "neutral"))
    }
}
