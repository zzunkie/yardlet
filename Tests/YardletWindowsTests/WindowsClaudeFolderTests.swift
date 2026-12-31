import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsClaudeFolderTests: XCTestCase {
    func testOneAnswerServesEveryTaskOfAnAccountUnlessTheFolderIsNamedFromTheTask() {
        let home = URL(filePath: "C:/Users/person"), one = URL(filePath: "C:/one"), two = URL(filePath: "C:/two")
        func folders(_ environment: [String: String]) -> [String] {
            let place = ClaudeSubagentTranscriptReader.configDirectories(connection: nil, environment: environment, homeURL: home)
            for folder in [one, two] {
                XCTAssertEqual(place(folder), ClaudeSubagentTranscriptReader.configDirectory(
                    connection: nil, environment: environment, homeURL: home, workspaceURL: folder))
            }
            return [one, two].map { place($0).nativePath }
        }
        XCTAssertEqual(Set(folders([:])).count, 1)
        XCTAssertEqual(Set(folders(["CLAUDE_CONFIG_DIR": "C:\\accounts\\a"])).count, 1)
        XCTAssertEqual(Set(folders(["CLAUDE_CONFIG_DIR": "own"])).count, 2)
    }
}
