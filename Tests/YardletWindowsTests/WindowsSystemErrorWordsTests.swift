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
        XCTAssertEqual(words(refusal(225)), WindowsErrorWords.of(225))
        XCTAssertNotNil(words(refusal(225)))
        XCTAssertEqual(words(refusal(216)), L10n.format("Windows error %lld", Int64(216)))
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

    func testAnErrorsOwnWordsStay() {
        XCTAssertNil(words(WorkspaceFileError.tooLarge))
        XCTAssertNil(words(CocoaError(.fileNoSuchFile, userInfo: [NSLocalizedDescriptionKey: "Own words"])))
    }
}
