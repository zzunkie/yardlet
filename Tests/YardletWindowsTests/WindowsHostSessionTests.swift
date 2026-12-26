import Foundation
import WinSDK
import XCTest
@testable import NativeHarnessClient

final class WindowsHostSessionTests: XCTestCase {
    func testAnOuterClaudeSessionsVariablesAreFoundAndAPersonsOwnAreLeft() {
        let own = ["ANTHROPIC_API_KEY": "mine", "CLAUDE_CONFIG_DIR": "C:\\mine", "Path": "C:\\Windows"]
        XCTAssertEqual(HostSessionEnvironment.hostVariables(in: own), [])
        let host = own.merging(["CLAUDECODE": "1", "CLAUDE_CODE_SESSION_ID": "x", "SSH_CONNECTION": "10.0.0.2"]) { $1 }
        XCTAssertEqual(HostSessionEnvironment.hostVariables(in: host),
                       ["ANTHROPIC_API_KEY", "CLAUDECODE", "CLAUDE_CODE_SESSION_ID", "CLAUDE_CONFIG_DIR", "SSH_CONNECTION"])
    }

    func testThePlaceOfGitBashIsKept() {
        let host = ["CLAUDECODE": "1", "CLAUDE_CODE_GIT_BASH_PATH": "D:\\Git\\bin\\bash.exe"]
        XCTAssertEqual(HostSessionEnvironment.hostVariables(in: host), ["CLAUDECODE"])
    }

    func testAForgottenVariableIsGoneForTheAppAndItsPrograms() {
        let name = "YARDLET_TEST_FORGOTTEN_VARIABLE"
        XCTAssertEqual(_putenv_s(name, "outer"), 0)
        XCTAssertEqual(ProcessInfo.processInfo.environment[name], "outer")
        HostSessionEnvironment.forget(name)
        XCTAssertNil(ProcessInfo.processInfo.environment[name])
        XCTAssertNil(getenv(name))
        XCTAssertEqual(name.withCString(encodedAs: UTF16.self) { GetEnvironmentVariableW($0, nil, 0) }, 0)
    }
}
