import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsBuiltInSignInTests: XCTestCase {
    func testTheClientIDsBesideTheAppAreRead() throws {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "yardlet-sign-ins-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = folder.appending(path: "NativeHarnessClient.exe")
        XCTAssertNil(WindowsBuiltInSignIns.read(besides: app), "A build without the file has none")

        let file = folder.appending(path: WindowsBuiltInSignIns.fileName)
        try Data(#"{"YardletGitHubOAuthClientID": "abc", "YardletMicrosoftOAuthClientID": "11111111-2222-3333-4444-555555555555"}"#.utf8)
            .write(to: file)
        let read = WindowsBuiltInSignIns.read(besides: app)
        XCTAssertEqual(GitHubDeviceSignIn.clientID(from: read), "abc")
        XCTAssertEqual(MicrosoftOAuth.BuiltInApp.from(info: read)?.clientID, "11111111-2222-3333-4444-555555555555")
        XCTAssertNil(GoogleOAuth.BuiltInApp.from(info: read))

        try Data("not json".utf8).write(to: file)
        XCTAssertNil(WindowsBuiltInSignIns.read(besides: app))
    }
}
