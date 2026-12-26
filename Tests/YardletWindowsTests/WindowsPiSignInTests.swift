import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsPiSignInTests: XCTestCase {
    func testATypedCommandKeepsItsArgumentsAndItsResult() async throws {
        let shell = try XCTUnwrap(CLIInstallCatalog.localTool(named: "powershell"))
        let launch = try XCTUnwrap(WindowsTypedCommand.launch(
            shell, arguments: ["-NoProfile", "-Command", "Write-Output 'it''s here'; exit 5"], typing: ""))
        let process = Process(), output = Pipe()
        process.executableURL = launch.executable
        process.arguments = launch.arguments
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let words = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 5, words)
        XCTAssertEqual(words.trimmingCharacters(in: .whitespacesAndNewlines), "it's here")
    }

    func testATypedCommandWaitsForTheWordsItAnswers() async throws {
        let shell = try XCTUnwrap(CLIInstallCatalog.localTool(named: "powershell"))
        let program = """
            Start-Sleep 3; while ([Console]::KeyAvailable) { [void][Console]::ReadKey($true); 'typed too early' }
            '? for shortcuts'; 'heard ' + (Read-Host)
            """
        let launch = try XCTUnwrap(WindowsTypedCommand.launch(
            shell, arguments: ["-NoProfile", "-Command", program], typing: "/logout\r", after: "? for shortcuts"))
        let console = try WindowsPseudoConsole(program: ExecutableLookup.current.nativePath(launch.executable),
                                               arguments: launch.arguments, environment: ProcessInfo.processInfo.environment,
                                               folder: ExecutableLookup.current.nativePath(FileManager.default.temporaryDirectory),
                                               size: TerminalGrid(columns: 80, rows: 20))
        let seen = SeenOutput()
        let code = await withCheckedContinuation { done in
            console.follow { seen.add($0) } exit: { done.resume(returning: $0) }
        }
        XCTAssertEqual(code, 0, seen.text)
        XCTAssertTrue(seen.text.contains("heard /logout"), seen.text)
        XCTAssertFalse(seen.text.contains("too early"), seen.text)
    }

    func testATypedCommandQuotesWhatItTypes() {
        let script = WindowsTypedCommand.script(["C:\\it's\\pi.exe", "one two"], typing: "/login 'x'\r")
        XCTAssertTrue(script.contains("::Later('/login ''x''\r', "), script)
        XCTAssertTrue(script.contains("; & 'C:\\it''s\\pi.exe' 'one two'; "), script)
        XCTAssertEqual(WindowsInstallConsole.quoted("C:\\it\u{2019}s\\pi.exe"), "'C:\\it\u{2019}\u{2019}s\\pi.exe'")
    }

    func testOnlyAPiAccountWithoutAProviderAsksForOne() {
        func account(_ harness: HarnessKind, provider: String?, saved: String? = nil) -> AccountChoice {
            let connection = saved.map {
                ProviderConnection(id: "saved", name: "Work", harness: harness, providerID: $0, homePath: "home",
                                   credentialSelector: nil)
            }
            return AccountChoice(harness: harness, connection: connection, snapshot: HarnessAccountSnapshot(
                id: "test", harness: harness, providerID: provider, state: .unknown, accountLabel: nil, detail: "",
                credentialOwner: "Test", checkedAt: .distantPast, usage: [], canLogin: true, canLogout: false))
        }
        let offered = AccountAddition.piProviders
        XCTAssertEqual(AccountAddition.providers(toConnect: account(.pi, provider: nil)), offered)
        XCTAssertEqual(AccountAddition.providers(toConnect: account(.pi, provider: "anthropic")), offered)
        XCTAssertEqual(AccountAddition.providers(toConnect: account(.pi, provider: "mistral")),
                       offered + [AccountAddition.Provider(id: "mistral", title: "mistral")])
        XCTAssertEqual(AccountAddition.providers(toConnect: account(.pi, provider: nil, saved: "openai")), [])
        XCTAssertEqual(AccountAddition.providers(toConnect: account(.openCode, provider: nil)), [])
    }

    func testAPiSignInKeepsTheAccountAndTakesTheChosenProvider() {
        let saved = ProviderConnection(id: "saved", name: "Work", harness: .pi, providerID: nil, homePath: "home",
                                       credentialSelector: nil)
        let chosen = AccountAddition.connection(signingInTo: "openrouter", for: .pi, saved)
        XCTAssertEqual(chosen, ProviderConnection(id: "saved", name: "Work", harness: .pi, providerID: "openrouter",
                                                  homePath: "home", credentialSelector: nil))
        XCTAssertEqual(AccountAddition.connection(signingInTo: "google", for: .pi, nil)?.providerID, "google")
        XCTAssertNil(AccountAddition.connection(signingInTo: "google", for: .pi, nil)?.homePath)
        XCTAssertEqual(AccountAddition.connection(signingInTo: nil, for: .pi, chosen), chosen)
        XCTAssertNil(AccountAddition.connection(signingInTo: nil, for: .codex, nil))
    }
}
