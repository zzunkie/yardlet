import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsHarnessInstallTests: XCTestCase {
    func testThePathWindowsKeepsReachesTheAppsPrograms() throws {
        let folders = SystemSearchPath.folders
        XCTAssertTrue(folders.contains { $0.lowercased().hasSuffix("\\system32") }, folders.description)
        XCTAssertFalse(folders.contains { $0.contains("%") }, folders.description)
        let lookup = ExecutableLookup.current
        let path = lookup.folders(in: lookup.searchPath(in: RuntimeProcessEnvironment.app)).map { $0.lowercased() }
        for folder in folders {
            let name = folder.lowercased()
            XCTAssertTrue(path.contains(name) || path.contains { $0 + "\\" == name || $0 == name + "\\" }, folder)
        }
    }

    func testAnInstallShowsItsCommandAndStaysOpenOnlyWhenItFails() async throws {
        let shell = try XCTUnwrap(CLIInstallCatalog.localTool(named: "powershell"))
        for (code, input) in [(0, ""), (3, "\n")] {
            let option = CLIInstallOption(harness: .kimiCode, recipe: .powerShell(URL(string: "https://example.test/it's.ps1")!),
                                          executableURL: shell,
                                          arguments: CLIInstallRecipe.powerShellArguments("Write-Output 'ran'; exit \(code)"))
            let process = Process(), output = Pipe(), keys = Pipe()
            process.executableURL = shell
            process.arguments = CLIInstallRecipe.powerShellArguments(WindowsInstallConsole.script(for: option))
            process.standardOutput = output
            process.standardError = output
            process.standardInput = keys
            try process.run()
            keys.fileHandleForWriting.write(Data(input.utf8))
            try keys.fileHandleForWriting.close()
            let words = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, Int32(code), words)
            XCTAssertTrue(words.contains("> irm https://example.test/it's.ps1 | iex"), words)
            XCTAssertTrue(words.contains("ran"), words)
        }
    }

    func testAnInstallThatLeavesNothingSaysSo() throws {
        let words = try XCTUnwrap(WindowsInstallConsole.failure(of: .pi, exitCode: 0, isFound: false))
        XCTAssertTrue(words.contains(HarnessKind.pi.displayName), words)
        XCTAssertNil(WindowsInstallConsole.failure(of: .pi, exitCode: 0, isFound: true))
        XCTAssertNil(WindowsInstallConsole.failure(of: .pi, exitCode: 3, isFound: false))
        XCTAssertNil(WindowsInstallConsole.failure(of: .pi, exitCode: nil, isFound: false))
    }

    func testEachWayToInstallAHarnessIsFoundOnThisPC() {
        for descriptor in HarnessCatalog.builtIns {
            let options = CLIInstallCatalog.options(for: descriptor.id)
            XCTAssertEqual(options.isEmpty, descriptor.isLegacy || descriptor.id == .openCode, descriptor.displayName)
            XCTAssertTrue(options.first.map { $0.recipe.tool == "powershell" } ?? true, descriptor.displayName)
        }
    }
}
