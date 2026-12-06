import Foundation
import XCTest
@testable import NativeHarnessClient

final class HarnessLongCommandLimitTests: XCTestCase {
    func testClaudeStartsWithTheBackgroundCommandCeilingLifted() {
        let environment = ClaudeProcessTransport.environment(
            base: ["HOME": "/Users/test", "PATH": "/usr/bin", "CLAUDECODE": "1"],
            overrides: ["CLAUDE_CONFIG_DIR": "/Users/test/claude-account"]
        )
        XCTAssertEqual(environment["BASH_MAX_TIMEOUT_MS"], "2147483647")
        XCTAssertEqual(environment["BASH_MAX_TIMEOUT_MS"], ClaudeProcessTransport.backgroundCommandCeilingMilliseconds)
        XCTAssertNil(environment["BASH_DEFAULT_TIMEOUT_MS"],
                     "The default also moves when a foreground command goes to the background, so it stays the CLI's")
        XCTAssertEqual(environment["CLAUDE_CODE_ENTRYPOINT"], "native-harness-client")
        XCTAssertNil(environment["CLAUDECODE"])
        XCTAssertEqual(environment["CLAUDE_CONFIG_DIR"], "/Users/test/claude-account")
        XCTAssertEqual(environment["CLAUDE_CODE_ENABLE_SDK_FILE_CHECKPOINTING"], "true")
    }

    func testOnlyClaudeGetsTheVariable() {
        let base = ["HOME": "/Users/test", "PATH": "/usr/bin"]
        XCTAssertNil(RuntimeProcessEnvironment.values(executableURL: URL(filePath: "/opt/homebrew/bin/codex"),
                                                      base: base)["BASH_MAX_TIMEOUT_MS"])
        XCTAssertNil(RuntimeProcessEnvironment.accountScoped(base)["BASH_MAX_TIMEOUT_MS"])
        XCTAssertNil(RuntimeProcessEnvironment.accountScoped(base.merging(["YARDLET_ACCOUNT_ENVIRONMENT": "isolated"]) { $1 })[
            "BASH_MAX_TIMEOUT_MS"])
        XCTAssertNotNil(ClaudeProcessTransport.environment(base: base, overrides: [:])["BASH_MAX_TIMEOUT_MS"])
    }

    func testAValueTheUserSetForClaudeWins() {
        let fromShell = ClaudeProcessTransport.environment(base: ["BASH_MAX_TIMEOUT_MS": "900000"], overrides: [:])
        XCTAssertEqual(fromShell["BASH_MAX_TIMEOUT_MS"], "900000")
        let fromAccount = ClaudeProcessTransport.environment(base: [:], overrides: ["BASH_MAX_TIMEOUT_MS": "3600000"])
        XCTAssertEqual(fromAccount["BASH_MAX_TIMEOUT_MS"], "3600000")
    }
}
