import Foundation
@testable import NativeHarnessClient
import XCTest

final class CLIFailureWordsTests: XCTestCase {
    private func summary(_ stderr: String, _ stdout: String = "", code: Int32 = 1) -> String {
        CLICommandResult(exitCode: code, stdout: stdout, stderr: stderr).failureSummary
    }

    private let log = #"npm error A complete log of this run can be found in: C:\Users\me\npm-cache\_logs\2026-12-31T23_51_38_736Z-debug-0.log"#

    func testNpmNamesTheFileAnotherProgramHolds() {
        func told(_ code: String) -> String {
            summary([
                "npm warn deprecated glob@7.2.3: no longer supported", "npm error code \(code)", "npm error syscall rename",
                #"npm error path C:\Users\me\npm\node_modules\made-up-try\run.exe"#,
                #"npm error dest C:\Users\me\npm\node_modules\.made-up-try-l9HXu84t\run.exe"#, "npm error errno -4082",
                #"npm error \#(code): resource busy or locked, rename 'C:\Users\me\npm\node_modules\made-up-try\run.exe'"#, log, ""
            ].joined(separator: "\r\n"))
        }
        XCTAssertEqual(told("EBUSY"), L10n.format("Another program has “%@” open. Close it there, then try again.", "run.exe"))
        XCTAssertEqual(told("EPERM"), WindowsErrorWords.refused("run.exe"))
        XCTAssertEqual(told("ENOSPC"), WindowsErrorWords.full)
        XCTAssertTrue(told("EEXIST").hasPrefix("EEXIST: resource busy"))
    }

    func testNpmWithoutAConnectionSaysSo() {
        func told(_ code: String) -> String {
            summary([
                "npm error code \(code)", "npm error syscall connect", "npm error errno \(code)",
                "npm error FetchError: request to http://127.0.0.1:9/made-up-try failed, reason: connect \(code) 127.0.0.1:9",
                "npm error     at ClientRequest.emit (node:events:514:20)", "npm error   code: '\(code)',", "npm error }", "npm error",
                "npm error If you are behind a proxy, please make sure that the 'proxy' config is set properly.", log
            ].joined(separator: "\n"))
        }
        XCTAssertEqual(told("ECONNREFUSED"), L10n.string("Couldn't connect to the server."))
        XCTAssertEqual(told("ENOTFOUND"), L10n.string("The server couldn't be found. Check your internet connection."))
        XCTAssertEqual(told("ETIMEDOUT"), L10n.string("The server took too long to answer."))
        XCTAssertTrue(told("EPROTO").hasPrefix("FetchError: request to http://127.0.0.1:9/"))
    }

    func testNpmTellsWhatAnInstallScriptSaid() {
        XCTAssertEqual(summary([
            "npm error code 1", #"npm error path C:\npm\node_modules\made-up-try"#, "npm error command failed",
            #"npm error command C:\WINDOWS\system32\cmd.exe /d /s /c node install.js"#, "npm error Downloading 1.2.0",
            "npm error Error: no build for this PC", "npm error     at main (install.js:4:9)", log
        ].joined(separator: "\n")), "Error: no build for this PC")
        XCTAssertEqual(summary([
            "npm error code 1", #"npm error path C:\npm\node_modules\made-up-try"#, "npm error command failed",
            #"npm error command C:\WINDOWS\system32\cmd.exe /d /s /c node install.js"#, log
        ].joined(separator: "\n")), L10n.format("exit code %lld", Int64(1)))
        XCTAssertEqual(summary("npm ERR! code E404\nnpm ERR! 404 Not Found - GET http://127.0.0.1:9/made-up-try\nnpm ERR! 404\n"),
                       "404 Not Found - GET http://127.0.0.1:9/made-up-try")
    }

    func testOtherProgramsTellTheirReason() {
        XCTAssertEqual(summary("Error: no space\n    at main (cli.js:1:2)\n"), "Error: no space")
        XCTAssertEqual(summary("first\nlast\n"), "last")
        XCTAssertEqual(summary(" \n", "only here\n"), "only here")
        XCTAssertEqual(summary(String(repeating: "a", count: 400)).count, 160)
    }

    func testAnUpdateWithoutWordsTellsHowItEnded() {
        XCTAssertEqual(summary("", code: 3), L10n.format("exit code %lld", Int64(3)))
        XCTAssertEqual(summary("", code: -1_073_741_819),
                       L10n.string("The program crashed. Try again. If it keeps crashing, update it or install it again."))
        XCTAssertEqual(summary("", code: -532_462_766), L10n.format("Exit code %@", "0xE0434352"))
    }

    func testAMissingProgramSaysWhatToDoInOneLine() {
        let words = HarnessAdapterError.runtimeNotFound(URL(filePath: #"C:\Tools\claude.exe"#)).localizedDescription
        XCTAssertTrue(words.contains(#"C:\Tools\claude.exe"#), words)
        XCTAssertFalse(words.contains("\n"))
        XCTAssertEqual(words, L10n.format("“%@” wasn't found. Install it again, or choose another program in Settings › Harnesses.",
                                          #"C:\Tools\claude.exe"#))
    }
}
