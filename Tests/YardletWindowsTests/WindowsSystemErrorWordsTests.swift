import Foundation
import FoundationNetworking
import XCTest
@testable import NativeHarnessClient

final class WindowsSystemErrorWordsTests: XCTestCase {
    private enum Unnamed: Error { case one }

    private func words(_ error: any Error) -> String? { WindowsSystemErrorWords.of(error as NSError) }

    private func words(_ work: () throws -> Void) -> String? {
        do { try work() } catch { return words(error) }
        return nil
    }

    func testFileErrorsNameTheFileInTheAppsLanguage() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "yardlet 오류 \(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertEqual(words { _ = try Data(contentsOf: root.appending(path: "없는 파일.txt")) },
                       L10n.format("“%@” doesn't exist.", "없는 파일.txt"))
        XCTAssertEqual(words { try Data().write(to: root) },
                       L10n.format("Windows doesn't allow access to “%@”. Another program may have it open.", root.lastPathComponent))
        XCTAssertEqual(words { _ = try JSONDecoder().decode([Int].self, from: Data("x".utf8)) }, L10n.string("The content can't be read."))
        XCTAssertEqual(words(CocoaError(.fileWriteOutOfSpace)), L10n.string("There isn't enough space on the disk."))
        XCTAssertEqual(words(POSIXError(.ENOSPC)), L10n.string("There isn't enough space on the disk."))
    }

    func testAProgramWindowsRefusesToStartGivesWindowsReason() {
        func refusal(_ code: Int) -> CocoaError {
            CocoaError(.fileReadUnknown, userInfo: [NSUnderlyingErrorKey: NSError(domain: "org.swift.Foundation.WindowsError", code: code)])
        }
        XCTAssertEqual(words(refusal(225)), L10n.string(
            "Virus protection blocked this file. If you trust it, allow it in Windows Security or your antivirus app."))
        for code in [193, 216] {
            XCTAssertEqual(words(refusal(code)), L10n.string(
                "This program can't run on this PC. It is damaged or made for another kind of processor."))
        }
        for code in [1260, 4551] {
            XCTAssertEqual(words(refusal(code)), L10n.string(
                "A security policy of this PC blocks this program. Ask whoever manages this PC to allow it."))
        }
        XCTAssertEqual(words(refusal(0x2FFF_FFFF)), L10n.format("Windows couldn't do this (error %lld).", Int64(0x2FFF_FFFF)))
    }

    func testARefusedStartNamesTheProgramThatWasRefused() {
        let program = URL(filePath: #"C:\Tools\cursor-agent.cmd"#), executable = URL(filePath: #"C:\Node\node.exe"#)
        func told(_ code: Int, _ arguments: [String] = ["--print"]) -> String {
            let error = CocoaError(.fileReadUnknown, userInfo: [
                NSUnderlyingErrorKey: NSError(domain: WindowsFileOpening.errorDomain, code: code)])
            let failure = WindowsProgramStart.failure(error, of: program, running: executable, arguments: arguments)
            return words(failure) ?? failure.localizedDescription
        }
        for code in [5, 193, 216, 225, 226, 1260, 4551] {
            XCTAssertEqual(told(code), WindowsErrorWords.known(UInt32(code), about: "node.exe"), "\(code)")
            XCTAssertTrue(told(code).contains("node.exe"), "\(code)")
        }
        for code in [32, 33] {
            XCTAssertEqual(told(code), L10n.format("“%@” is in use, perhaps by its own update. Try again in a moment.", "node.exe"))
        }
        let long = String(repeating: "가", count: 40_000)
        XCTAssertEqual(told(206, ["--print", long]), L10n.format(
            "Windows can't hand this much text to “%@” when it starts. Shorten the message, or put the long part in a file and name that file.",
            "cursor-agent.cmd"))
        XCTAssertFalse(told(206).contains("cursor-agent.cmd"))
        XCTAssertFalse(told(2).contains(".exe"))
    }

    func testACauseIsSaidEvenWhenTheErrorOnlyNamesTheFile() {
        func failure(_ code: Int32) -> String? {
            words(WindowsFileOpening.failure(UInt32(code), .fileReadUnknown, at: #"C:\Work\메모.txt"#))
        }
        XCTAssertEqual(failure(32), L10n.format("Another program has “%@” open. Close it there, then try again.", "메모.txt"))
        XCTAssertEqual(failure(112), L10n.string("There isn't enough space on the disk."))
        XCTAssertEqual(failure(2), L10n.format("“%@” doesn't exist.", "메모.txt"))
        XCTAssertEqual(failure(206), L10n.format(
            "The path of “%@” is too long for Windows. Move it to a folder with a shorter path.", "메모.txt"))
        XCTAssertEqual(failure(362), L10n.format(
            "“%@” is only in the cloud, and the app that syncs it, such as OneDrive, isn't running. Start that app, then try again.",
            "메모.txt"))
        XCTAssertEqual(failure(395), L10n.format(
            "“%@” is kept in the cloud and couldn't be downloaded. Check your internet connection and the app that syncs it, such as OneDrive.",
            "메모.txt"))
        let start = L10n.format("Windows can't read or change “%@” now.", "메모.txt")
        XCTAssertEqual(failure(1117), WindowsErrorWords.of(1117).map { start + " " + $0 })
    }

    func testConnectionErrorsAreInTheAppsLanguage() {
        let lost = URLError(.cannotFindHost, userInfo: [NSLocalizedDescriptionKey: "Could not resolve host: tools.example"])
        XCTAssertEqual(words(lost), L10n.string("The server couldn't be found. Check your internet connection."))
        XCTAssertEqual(words(URLError(.timedOut)), L10n.string("The server took too long to answer."))
        let other = URLError(.unknown, userInfo: [NSLocalizedDescriptionKey: "code 7"])
        XCTAssertEqual(words(other), L10n.format("The connection failed: %@", "code 7"))
        let proxy = URLError(.cannotConnectToHost, userInfo: [NSLocalizedDescriptionKey: ProxySignIn.words])
        XCTAssertEqual(words(proxy), ProxySignIn.words)
    }

    func testTheAppUsesTheseWordsWhereItShowsAnError() {
        XCTAssertEqual(WorkspaceFileError.words(for: POSIXError(.ENOSPC)), L10n.string("There isn't enough space on the disk."))
        XCTAssertEqual(WorkspaceFileError.words(for: Unnamed.one),
                       L10n.format("The operation couldn't be completed (%@ %lld).", "Unnamed", Int64(0)))
    }

    func testAResultOfWindowsKeepsItsCodeBehindTheWords() {
        let refused = WindowsErrorWords.result(0x8007_0005)
        XCTAssertTrue(refused.hasSuffix("(0x80070005)"), refused)
        XCTAssertEqual(WindowsErrorWords.of(0x8007_0005).map { $0 + " (0x80070005)" }, refused)
        XCTAssertEqual(WindowsErrorWords.result(0xA0FF_FFFE), L10n.format("Windows couldn't do this (error %lld).", Int64(0xA0FF_FFFE)))
        XCTAssertNil(WindowsErrorWords.of(Unnamed.one))
    }

    func testAnErrorsOwnWordsStay() {
        XCTAssertNil(words(WorkspaceFileError.tooLarge))
        XCTAssertNil(words(CocoaError(.fileNoSuchFile, userInfo: [NSLocalizedDescriptionKey: "Own words"])))
    }
}
