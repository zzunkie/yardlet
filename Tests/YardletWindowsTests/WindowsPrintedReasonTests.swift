import XCTest
@testable import NativeHarnessClient

final class WindowsPrintedReasonTests: XCTestCase {
    private let missingModule = """
    node:internal/modules/cjs/loader:1143
      throw err;
      ^

    Error: Cannot find module 'C:\\Tools\\agent\\cli.js'
        at Module._resolveFilename (node:internal/modules/cjs/loader:1140:15)
        at Module._load (node:internal/modules/cjs/loader:981:27)
        at Function.executeUserEntryPoint [as runMain] (node:internal/modules/run_main:128:12)
        at node:internal/main/run_main_module:28:49 {
      code: 'MODULE_NOT_FOUND',
      requireStack: []
    }

    Node.js v24.4.0
    """

    func testACrashOfNodeIsToldByItsErrorFirst() throws {
        let told = try XCTUnwrap(PrintedReason.words(in: missingModule)).components(separatedBy: "\n")
        XCTAssertEqual(told.count, 9)
        XCTAssertEqual(told.first, #"Error: Cannot find module 'C:\Tools\agent\cli.js'"#)
        XCTAssertEqual(told.last, "Node.js v24.4.0")
        let error = HarnessAdapterError.processExited(code: 1, message: missingModule)
        XCTAssertTrue(TranscriptRecoveryProjection.errorSummary(error.localizedDescription).contains("Cannot find module"))
    }

    func testTheLineThatNamesTheReasonIsFound() {
        func first(_ printed: String) -> String? { PrintedReason.words(in: printed)?.components(separatedBy: "\n").first }
        for line in ["error: unknown option '--stdio'", "TypeError [ERR_INVALID_ARG]: The path is wrong", "agent: error: no model",
                     "Error loading config.toml", "[main] ERROR: no disk", "openai.AuthenticationError: 401"] {
            XCTAssertEqual(first("Starting\n\(line)\nSee --help"), line)
        }
        for line in ["0 errors found", "const terror = 1", "throw new Error(message)", "error: {", "error: undefined,", "Errors were kept"] {
            XCTAssertEqual(first("Starting\n\(line)\nSee --help"), "See --help", line)
        }
        XCTAssertEqual(first("Error: one\nError: two\nbye"), "Error: two")
    }

    func testACrashOfARustProgramIsToldByItsMessage() {
        func first(_ printed: String) -> String? { PrintedReason.words(in: printed)?.components(separatedBy: "\n").first }
        let place = "thread 'main' panicked at src\\session.rs:10:5:"
        let hint = "note: run with `RUST_BACKTRACE=1` environment variable to display a backtrace"
        XCTAssertEqual(first("Starting\n\(place)\nno session is open\n\(hint)"), "no session is open")
        XCTAssertEqual(first("error: old\n\(place)\nno session is open\nstack backtrace:\n   0: main\n\(hint)"), "no session is open")
        XCTAssertEqual(first("\(place)\n\(hint)"), place)
        XCTAssertEqual(first("thread 'main' panicked at 'no session is open', src\\session.rs:10:5\n\(hint)"),
                       "thread 'main' panicked at 'no session is open', src\\session.rs:10:5")
        XCTAssertNotNil(HarnessAdapterError.ending(code: 0, printed: "\(place)\nno session is open"))
    }

    func testAWarningIsToldOnlyWhenNothingElseWasPrinted() {
        func first(_ printed: String) -> String? { PrintedReason.words(in: printed)?.components(separatedBy: "\n").first }
        let warnings = ["(node:12) [DEP0040] DeprecationWarning: The `punycode` module is deprecated.",
                        "(Use `node --trace-deprecation ...` to show where the warning was created)",
                        "(Use `node --trace-warnings ...` to show where the warning was created)", "Warning: the settings are old", "note: see --help"]
        for warning in warnings {
            XCTAssertEqual(first("gave up\n\(warning)"), "gave up")
            XCTAssertEqual(first(warning), warning)
        }
    }

    func testColoursAndOtherControlSignsAreNotShown() {
        XCTAssertEqual(PrintedReason.words(in: "\u{1B}[2J\u{1B}[31mError: no \u{1B}[1mmodel\u{1B}[0m\r\n"), "Error: no model")
        XCTAssertEqual(PrintedReason.words(in: "\u{1B}]0;agent\u{07}\u{1B}]8;;https://a.example\u{1B}\\Error: no\tdisk\u{1B}]8;;\u{1B}\\\u{08}\u{00}"),
                       "Error: no\tdisk")
        XCTAssertNil(PrintedReason.words(in: "\u{1B}[0m\n\u{07}"))
        XCTAssertNotNil(HarnessAdapterError.ending(code: 0, printed: "\u{1B}[31mError: no model\u{1B}[0m"))
    }

    func testOnlyTheLastPrintedLinesAreTold() {
        XCTAssertNil(PrintedReason.words(in: " \r\n"))
        XCTAssertEqual(PrintedReason.words(in: "one\r\n"), "one")
        XCTAssertEqual(PrintedReason.words(in: "Error: one\r\n\r\n  two \n"), "Error: one\ntwo")
        XCTAssertEqual(PrintedReason.words(in: "one\ntwo"), "two\none\ntwo")
        XCTAssertEqual(PrintedReason.words(in: (1...20).map { "line \($0)" }.joined(separator: "\n"))?.hasPrefix("line 20\nline 13\n"), true)
        XCTAssertEqual(PrintedReason.words(in: String(repeating: "가", count: 2000))?.count, 800)
    }

    func testALongLineThatNamesTheErrorIsShortened() throws {
        let long = "Error: the answer was " + String(repeating: "x", count: 2000)
        let told = try XCTUnwrap(PrintedReason.words(in: "Starting\n\(long)\nbye")).components(separatedBy: "\n")
        XCTAssertEqual(told.first, long.prefix(799) + "…")
        XCTAssertEqual(told.last, "bye")
        let code = String(repeating: "x", count: 900) + " Error: no"
        XCTAssertEqual(PrintedReason.words(in: "Starting\n\(code)\nbye"), "bye\nStarting\nbye")
        let message = String(repeating: "y", count: 900)
        XCTAssertEqual(PrintedReason.words(in: "thread 'main' panicked at a.rs:1:1:\n\(message)")?.hasPrefix("yyy"), true)
    }

    func testTheDetailsAreMadeOfWholeLines() {
        let lines = (1...8).map { "\($0)" + String(repeating: "z", count: 299) }
        XCTAssertEqual(PrintedReason.words(in: lines.joined(separator: "\n")), [lines[7], lines[6], lines[7]].joined(separator: "\n"))
    }

    func testASignInPrintedBeforeALongEndIsStillSeen() {
        let printed = "Please run /login\n" + (1...20).map { "Error: line \($0)" }.joined(separator: "\n")
        let told = HarnessAdapterError.processExited(code: 1, message: printed).localizedDescription
        XCTAssertTrue(ProviderSignIn.asksToSignIn(told))
        let code = String(repeating: "x", count: 900) + "Please run /login\nError: out of memory"
        XCTAssertFalse(ProviderSignIn.asksToSignIn(HarnessAdapterError.processExited(code: 1, message: code).localizedDescription))
    }

    func testOnlyWhatAProgramPrintedAtItsEndIsItsReason() {
        let start = ContinuousClock.now
        func told(_ printed: [(Int, String)], endingAt end: Int, code: Int32 = 1) -> String? {
            var words = LastWords()
            for (second, text) in printed { words.add(Data(text.utf8), at: start + .seconds(second)) }
            return HarnessAdapterError.ending(code: code, printed: words.text(before: start + .seconds(end)))?.localizedDescription
        }
        let codeAlone = L10n.format("Harness process exited (%@)", "1")
        XCTAssertEqual(told([(0, "Failed to authenticate with a tool server\nunexpected status 503\n")], endingAt: 60), codeAlone)
        XCTAssertEqual(told([], endingAt: 0), codeAlone)
        XCTAssertEqual(told([(0, "Error: no disk\n")], endingAt: 8), L10n.format("Harness process exited (%@): %@", "1", "Error: no disk"))
        XCTAssertEqual(told([(0, "Please run /login\n"), (60, "Error: no "), (61, "disk\n")], endingAt: 65),
                       L10n.format("Harness process exited (%@): %@", "1", "Error: no disk"))
        XCTAssertEqual(told([(60, "Please run /login\n")], endingAt: 61).map(ProviderSignIn.asksToSignIn), true)
        XCTAssertNil(told([(0, "a warning\n")], endingAt: 1, code: 0))
        XCTAssertNil(told([(0, "Error: no disk\n")], endingAt: 60, code: 0))
        XCTAssertEqual(told([(0, "Error: no disk\n")], endingAt: 1, code: 0),
                       L10n.format("Harness process exited (%@): %@", "0", "Error: no disk"))
    }

    func testTheLastWordsKeepOnlyAsMuchAsTheyMay() {
        let start = ContinuousClock.now
        var words = LastWords(limit: 6)
        for index in 0..<50 { words.add(Data("가\(index % 10)\n".utf8), at: start + .milliseconds(index * 100)) }
        XCTAssertEqual(words.text(before: start + .seconds(5)), "가9")
        XCTAssertEqual(words.text(before: start + .seconds(60)), "")
    }

    func testAnEndKeepsTheWholeTextItWasGiven() {
        XCTAssertEqual(HarnessAdapterError.ending(code: 1, printed: missingModule), .processExited(code: 1, message: missingModule))
        XCTAssertNil(HarnessAdapterError.ending(code: 0, printed: "\n"))
        XCTAssertEqual(HarnessAdapterError.ending(code: 3, printed: ""), .processExited(code: 3, message: ""))
    }

    func testACrashOfWindowsIsShownByItsWholeCode() {
        func told(_ code: Int32) -> String { HarnessAdapterError.processExited(code: code, message: "bye").localizedDescription }
        for (code, shown) in [(-1_073_741_819, "0xC0000005"), (-1_073_741_515, "0xC0000135"), (-532_462_766, "0xE0434352"),
                              (-1, "-1"), (0, "0"), (3, "3"), (137, "137")] as [(Int32, String)] {
            XCTAssertEqual(told(code), L10n.format("Harness process exited (%@): %@", shown, "bye"))
        }
    }

    func testACrashWithoutWordsIsExplained() {
        func told(_ code: Int32, _ message: String = "") -> String {
            HarnessAdapterError.processExited(code: code, message: message).localizedDescription
        }
        let words = [
            (-1_073_741_515, "0xC0000135", "A file this program needs is missing or damaged. Install the program again."),
            (-1_073_741_795, "0xC000001D",
             "This program can't run on this PC. It is damaged or made for another kind of processor."),
            (-1_073_741_819, "0xC0000005", "The program crashed. Try again. If it keeps crashing, update it or install it again."),
            (-1_073_741_510, "0xC000013A", "Something outside Yardlet closed the program."),
            (1_073_807_364, "0x40010004", "Something outside Yardlet closed the program.")
        ] as [(Int32, String, String)]
        for (code, shown, reason) in words {
            XCTAssertEqual(told(code), L10n.format("Harness process exited (%@): %@", shown, L10n.string(reason)))
            XCTAssertEqual(told(code, "Error: no disk"), L10n.format("Harness process exited (%@): %@", shown, "Error: no disk"))
            XCTAssertEqual(HarnessAdapterError.notRunning(code, printed: "", "It is not running").localizedDescription, told(code))
        }
        XCTAssertEqual(told(3), L10n.format("Harness process exited (%@)", "3"))
        XCTAssertEqual(HarnessAdapterError.notRunning(nil, printed: "", "It is not running"),
                       .processExited(code: -1, message: "It is not running"))
        XCTAssertEqual(HarnessAdapterError.notRunning(1, printed: "bye", "It is not running"), .processExited(code: 1, message: "bye"))
    }

    func testAnExitCodeOfWindowsIsShownByItsWholeCode() {
        XCTAssertEqual(HarnessAdapterError.exitWords(2), L10n.format("Exit code %lld", Int64(2)))
        XCTAssertEqual(HarnessAdapterError.exitWords(-1), L10n.format("Exit code %lld", Int64(-1)))
        XCTAssertEqual(HarnessAdapterError.exitWords(-1_073_741_510), L10n.format("Exit code %@", "0xC000013A"))
        XCTAssertEqual(HarnessAdapterError.exitWords(3_221_225_786), L10n.format("Exit code %@", "0xC000013A"))
    }
}
