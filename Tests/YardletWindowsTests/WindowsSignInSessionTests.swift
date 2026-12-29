import Foundation
@preconcurrency import SwiftTerm
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsSignInSessionTests: XCTestCase {
    private static let long = "https://claude.ai/oauth/authorize?code=true&client_id=abc&scope=user%3Aprofile&state=" + String(repeating: "x", count: 300)

    func testTheAddressOfASignInIsFoundInWhatIsPrinted() {
        let printed: [(output: String, address: String?)] = [
            ("\u{1B}[32mOpen https://auth.example.test/device\u{1B}[0m\r\n", "https://auth.example.test/device"),
            ("If the browser didn't open, visit: \(Self.long)\n\nPaste code here if prompted > ", Self.long),
            ("Visit (https://example.test/device).", "https://example.test/device"),
            ("Open \"https://example.test/login?a=1&b=2\", then enter the code", "https://example.test/login?a=1&b=2"),
            ("https://example.test/device?user_code=ABCD-1234!", "https://example.test/device?user_code=ABCD-1234"),
            ("│ https://example.test/device │", "https://example.test/device"),
            ("Docs: https://docs.example.test/start and https://example.test/device", "https://example.test/device"),
            ("https://example.test/home https://accounts.example.test/x", "https://accounts.example.test/x"),
            ("Read https://example.test/privacy", nil),
            ("Listening on http://localhost:1455/auth", nil),
            ("No address", nil)
        ]
        for (output, address) in printed {
            XCTAssertEqual(AccountLoginController.firstHTTPSURL(in: output)?.absoluteString, address, output)
        }
    }

    func testAnAddressBrokenAtTheWidthOfTheConsoleIsWhole() {
        let address = "https://example.test/device?state=" + String(repeating: "y", count: 60)
        func broken(at columns: Int, indent: Int) -> String {
            let pad = String(repeating: " ", count: indent), room = columns - 2 * indent
            let letters = Array(address)
            return stride(from: 0, to: letters.count, by: room).map {
                pad + String(letters[$0..<min($0 + room, letters.count)])
            }.joined(separator: "\n")
        }
        for (columns, indent) in [(40, 0), (40, 1), (50, 2)] {
            let output = "Open this page:\n" + broken(at: columns, indent: indent) + "\n\nWaiting"
            let joined = AccountLoginController.joiningAddresses(in: output, columns: columns)
            XCTAssertEqual(AccountLoginController.firstHTTPSURL(in: joined)?.absoluteString, address, "\(columns) \(indent)")
            XCTAssertTrue(joined.hasSuffix("\n\nWaiting"), joined)
        }
        for apart in ["https://example.test/device\nABCD-1234", address + "\nWaiting"] {
            XCTAssertEqual(AccountLoginController.joiningAddresses(in: apart, columns: 80), apart)
        }
    }

    func testAnAddressBehindALinkIsFound() {
        let screen = WindowsTerminalScreen(size: TerminalGrid(columns: 80, rows: 10))
        screen.terminal.feed(text: "\u{1B}]8;id=1;https://example.test/device\u{1B}\\Sign in here\u{1B}]8;;\u{1B}\\ or wait\r\n")
        let links = WindowsSignInSession.links(in: screen.terminal)
        XCTAssertEqual(links.map(\.absoluteString), ["https://example.test/device"])
        let progress = WindowsSignInSession.progress(SignInProgress(), reading: screen.terminal.unwrappedText, links: links,
                                                     columns: 80, of: command())
        XCTAssertEqual(progress.page, links.first)
        XCTAssertEqual(progress.phase, .browserHandoff)
        XCTAssertFalse(progress.asksForTyping)
    }

    func testAStageFollowsWhatTheProgramPrints() {
        func read(_ shown: String, _ command: AccountInteractiveCommand? = nil) -> SignInProgress {
            WindowsSignInSession.progress(SignInProgress(), reading: shown, links: [], columns: 80, of: command ?? self.command())
        }
        XCTAssertEqual(read("Starting").phase, .preparing)
        let device = read("Go to https://example.test/device\nCode: ABCD-1234\n")
        XCTAssertEqual(device.phase, .browserHandoff)
        XCTAssertEqual(device.code, "ABCD-1234")
        XCTAssertFalse(device.asksForTyping)
        XCTAssertTrue(read("Enter API key:").asksForTyping)
        XCTAssertEqual(read("Enter API key:").phase, .inputRequired)
        XCTAssertTrue(read("", command(interaction: .terminalRequired)).asksForTyping)
        let typed = read("", command(input: "/logout\r", operation: .disconnect, interaction: .terminalRequired))
        XCTAssertEqual(typed.phase, .inputRequired)
        XCTAssertFalse(typed.asksForTyping)
    }

    func testWhatIsOfferedFollowsTheStage() {
        typealias Phase = HarnessSignIn.Phase
        XCTAssertNil(Phase.browser(nil).offers)
        XCTAssertEqual(Phase.browser(URL(string: "https://example.test/sign-in")).offers, SignInOffers(opensPage: true))
        XCTAssertNil(Phase.console.offers)
        XCTAssertNil(Phase.inside(SignInProgress(phase: .cancelled)).offers)
        XCTAssertFalse(Phase.inside(SignInProgress(phase: .cancelled)).canCancel)
        XCTAssertNil(Phase.notSignedIn(nil).offers)
        XCTAssertEqual(Phase.notSignedIn(nil, hasDetails: true).offers?.details, L10n.string("Show CLI details"))
        let page = URL(string: "https://example.test/device")
        let offers = Phase.inside(SignInProgress(phase: .browserHandoff, page: page, code: "ABCD-1234")).offers
        XCTAssertEqual(offers, SignInOffers(code: "ABCD-1234", opensPage: true, details: L10n.string("Show CLI details")))
        XCTAssertEqual(Phase.inside(SignInProgress(phase: .inputRequired)).offers?.details, L10n.string("Continue setup"))
    }

    func testKeysAreOfferedOnlyWhileASignInRuns() {
        typealias Phase = HarnessSignIn.Phase
        for phase in [AccountConnectionPhase.preparing, .browserHandoff, .inputRequired] {
            XCTAssertTrue(Phase.inside(SignInProgress(phase: phase)).takesKeys)
        }
        for phase in [Phase.browser(nil), .console, .signedIn, .notSignedIn(nil, hasDetails: true), .notSignedOut(hasDetails: true),
                      .inside(SignInProgress(phase: .cancelled))] {
            XCTAssertFalse(phase.takesKeys)
        }
        func sent(_ key: SignInKey, applicationCursor: Bool = false) -> TerminalKeys.Action? {
            TerminalKeys.action(for: TerminalKeys.Press(key: key.code), hasSelection: false, applicationCursor: applicationCursor)
        }
        XCTAssertEqual(SignInKey.allCases.map { sent($0) }, ["\u{1B}[A", "\u{1B}[B", "\r"].map { .send(Array($0.utf8)) })
        XCTAssertEqual(sent(.up, applicationCursor: true), .send(Array("\u{1B}OA".utf8)))
    }

    func testTheKeyThatHidesTheTerminalLeavesASignIn() {
        typealias Press = TerminalKeys.Press
        let standard = SignInTerminalKeys(.standard)
        XCTAssertTrue(standard.leaves(Press(key: 0x4A, control: true)))
        XCTAssertFalse(standard.leaves(Press(key: 0x4A)))
        XCTAssertFalse(standard.leaves(Press(key: WindowsKeyChord.tab)))
        XCTAssertEqual(standard.words, L10n.format("Press %@ to leave the terminal.", "Ctrl+J"))
        let table = WindowsShortcutTable.standard.assigning(.letter("K", alt: true), to: .toggleTerminal, send: .return)
        let chosen = SignInTerminalKeys(table)
        XCTAssertTrue(chosen.leaves(Press(key: 0x4B, control: true, alt: true)))
        XCTAssertFalse(chosen.leaves(Press(key: 0x4A, control: true)))
        XCTAssertTrue(chosen.words.contains("Ctrl+Alt+K"))
        let none = SignInTerminalKeys(.standard.assigning(nil, to: .toggleTerminal, send: .return))
        XCTAssertTrue(none.leaves(Press(key: 0x4A, control: true)))
        XCTAssertTrue(SignInTerminalKeys.goesOn(Press(key: WindowsKeyChord.tab)))
        XCTAssertFalse(SignInTerminalKeys.goesOn(Press(key: WindowsKeyChord.tab, shift: true)))
        XCTAssertFalse(SignInTerminalKeys.goesOn(Press(key: WindowsKeyChord.tab, control: true)))
    }

    func testTabAndEscapeBelongToTheDialogOnlyAfterTheProgramEnded() {
        typealias Press = TerminalKeys.Press
        let presses = [Press(key: WindowsKeyChord.tab), Press(key: WindowsKeyChord.tab, shift: true), Press(key: WindowsKeyChord.escape)]
        for press in presses {
            XCTAssertTrue(SignInTerminalKeys.belongsToDialog(press, hasEnded: true))
            XCTAssertFalse(SignInTerminalKeys.belongsToDialog(press, hasEnded: false))
        }
        for press in [Press(key: WindowsKeyChord.enter), Press(key: 0x43, control: true), Press(key: WindowsKeyChord.tab, control: true)] {
            XCTAssertFalse(SignInTerminalKeys.belongsToDialog(press, hasEnded: true))
        }
    }

    func testEachStageOfASignInIsToldOnceWithoutTheCode() {
        typealias Phase = HarnessSignIn.Phase
        var voice = SignInVoice(), last: Phase?
        let now = ContinuousClock.now
        func told(_ phase: Phase?, after seconds: Int = 0) -> String? {
            voice.follow("one", phase, after: last, of: .codex, at: now)
            last = phase
            return voice.take("one", at: now + .seconds(seconds))
        }
        let name = HarnessKind.codex.displayName
        let handoff = Phase.inside(SignInProgress(phase: .browserHandoff))
        let withCode = Phase.inside(SignInProgress(phase: .browserHandoff, code: "ABCD-1234"))
        XCTAssertEqual(told(handoff), L10n.string("Continue in your browser"))
        XCTAssertNil(told(handoff))
        let words = told(withCode)
        XCTAssertTrue(words?.contains(L10n.string("Verification code")) == true)
        XCTAssertFalse(words?.contains("ABCD") == true)
        XCTAssertNil(told(handoff))
        XCTAssertNil(told(withCode))
        XCTAssertEqual(told(.notSignedIn("printed by the program")), L10n.format("%@ is still not signed in.", name))
        XCTAssertEqual(told(handoff), L10n.string("Continue in your browser"))
        XCTAssertEqual(told(.notSignedIn(HarnessSignIn.Phase.notCompleted)), L10n.string("Connection could not be completed"))
        XCTAssertEqual(told(handoff), L10n.string("Continue in your browser"))
        XCTAssertNil(told(.signedIn, after: 600))
        XCTAssertNil(told(nil))
    }

    func testAStageThatWasNotHeardWaitsForTheNewestOne() {
        var voice = SignInVoice()
        voice.follow("one", .browser(nil), after: nil, of: .codex)
        voice.follow("one", .signedIn, after: .browser(nil), of: .codex)
        XCTAssertTrue(voice.waits("one"))
        XCTAssertFalse(voice.waits("two"))
        XCTAssertEqual(voice.take("one"), L10n.format("Signed in to %@.", HarnessKind.codex.displayName))
        XCTAssertFalse(voice.waits("one"))
    }

    func testOnlyTheProgramsOwnProcessesAreEnded() {
        typealias Member = WindowsConsoleTree.Member
        let members: [Int32: Member] = [
            10: Member(parent: 1, hasOwnWindows: false),
            11: Member(parent: 10, hasOwnWindows: false),
            12: Member(parent: nil, hasOwnWindows: false),
            20: Member(parent: 11, hasOwnWindows: true),
            21: Member(parent: 20, hasOwnWindows: false),
            22: Member(parent: 21, hasOwnWindows: false)
        ]
        XCTAssertEqual(WindowsConsoleTree.withoutWindows(members), [10, 11, 12])
    }

    func testASignInIsReadAnsweredAndEnds() async throws {
        let words = "echo https://example.invalid/device& echo Code: ABCD-1234& set /p answer=Enter Region:& call exit %^answer%"
        let session = try await WindowsSignInSession.open(command(["/d", "/c", words]))
        await wait { session.progress.asksForTyping }
        XCTAssertEqual(session.progress.page?.absoluteString, "https://example.invalid/device")
        XCTAssertEqual(session.progress.code, "ABCD-1234")
        session.terminal.send("7\r")
        await wait { session.hasEnded }
        XCTAssertEqual(session.exitCode, 7)
        XCTAssertTrue(session.hasWords)
        await session.close()
    }

    func testCancellingEndsWhatTheProgramStarted() async throws {
        let before = pings()
        let session = try await WindowsSignInSession.open(command(["/d", "/c", "echo ready& ping -n 60 127.0.0.1 >nul"]))
        await wait { session.terminal.isRunningProgram && session.terminal.bufferText.contains("ready") }
        XCTAssertTrue(session.terminal.isRunningProgram)
        await wait { !pings().subtracting(before).isEmpty }
        let started = pings().subtracting(before)
        XCTAssertEqual(started.count, 1)
        await session.close()
        XCTAssertTrue(session.hasEnded)
        XCTAssertFalse(session.terminal.isRunning)
        await wait { !started.contains(where: isPing) }
        XCTAssertFalse(started.contains(where: isPing), "What the program started ends with it")
    }

    private func isPing(_ id: Int32) -> Bool { LiveProcessTable().name(of: id)?.lowercased().hasPrefix("ping") == true }

    private func pings() -> Set<Int32> {
        let parents = Dictionary(LiveProcessTable().entries().map { ($0.processID, $0.parentID) }, uniquingKeysWith: { first, _ in first })
        return Set(parents.keys.filter { id in
            guard isPing(id) else { return false }
            var parent = parents[id], steps = 0
            while let next = parent, next != ProcessInfo.processInfo.processIdentifier, steps < 8 {
                parent = parents[next]
                steps += 1
            }
            return parent == ProcessInfo.processInfo.processIdentifier
        })
    }

    func testAProgramThatIsMissingCannotBeOpened() async {
        let missing = AccountInteractiveCommand(executableURL: URL(filePath: #"C:\nothing\here.exe"#), arguments: [], initialInput: nil)
        do {
            _ = try await WindowsSignInSession.open(missing)
            XCTFail("It opened")
        } catch {
            XCTAssertEqual(error.localizedDescription, L10n.format("“%@” doesn't exist.", "here.exe"))
        }
    }

    private func command(_ arguments: [String] = [], input: String? = nil, operation: AccountConnectionOperation = .connect,
                         interaction: AccountConnectionInteraction = .guided) -> AccountInteractiveCommand {
        let shell = ProcessInfo.processInfo.environment["ComSpec"] ?? #"C:\Windows\System32\cmd.exe"#
        return AccountInteractiveCommand(executableURL: URL(filePath: shell), arguments: arguments, initialInput: input,
                                         operation: operation, interaction: interaction)
    }

    private func wait(_ isReady: () -> Bool) async {
        let limit = ContinuousClock.now + .seconds(20)
        while !isReady(), ContinuousClock.now < limit { try? await Task.sleep(for: .milliseconds(50)) }
    }
}
