import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsProgramPathTests: XCTestCase {
    private static let picture = URL(filePath: #"C:\shop\가 나\shot 1.png"#)
    private static let written = #"C:\shop\가 나\shot 1.png"#

    func testCodexGetsAndGivesBackPathsWindowsProgramsCanOpen() throws {
        let inputs: [CodexUserInput] = [
            .localImage(Self.picture, detail: .auto), .localAudio(Self.picture),
            .skill(name: "review", path: Self.picture), .mention(name: "shot 1.png", path: Self.picture)
        ]
        for input in inputs {
            XCTAssertEqual(input.jsonValue["path"]?.stringValue, Self.written)
            let read = try XCTUnwrap(CodexUserInput.decode(input.jsonValue))
            XCTAssertEqual(read.jsonValue, input.jsonValue)
            XCTAssertEqual(Self.place(of: read)?.isFileURL, true)
            XCTAssertEqual(Self.place(of: read)?.nativePath, Self.written)
        }
        let saved = JSONValue.object(["type": .string("localImage"), "path": .string("/C:/shop/가 나/shot 1.png")])
        XCTAssertEqual(CodexUserInput.decode(saved)?.jsonValue["path"]?.stringValue, Self.written)
        let share = JSONValue.object(["type": .string("localImage"), "path": .string(#"\\server\share\a.png"#)])
        XCTAssertEqual(CodexUserInput.decode(share)?.jsonValue["path"]?.stringValue, #"\\server\share\a.png"#)
    }

    func testAMentionThatIsNoFileStaysAsItIs() throws {
        let mention = JSONValue.object(["type": .string("mention"), "name": .string("Notes"), "path": .string("app://notes")])
        guard case let .mention(_, path) = try XCTUnwrap(CodexUserInput.decode(mention)) else { return XCTFail("No mention") }
        XCTAssertEqual(path.absoluteString, "app://notes")
        XCTAssertEqual(path.programPath, path.path(percentEncoded: false))
    }

    func testOtherProgramsGetWindowsPathsToo() throws {
        let folder = URL(filePath: #"C:\shop\one"#, directoryHint: .isDirectory)
        XCTAssertEqual(HarnessUserInput(text: "look", mentions: [Self.picture]).promptText, "look\n@" + Self.written)
        XCTAssertEqual(MuseProtocol.startSession(id: 1, commandID: "a", workspaceURL: folder)["params"]?["workspaceRoot"]?.stringValue,
                       #"C:\shop\one"#)
        XCTAssertEqual(YardletInstructionsLaunch.piArguments("words", workspaceURL: folder, environment: [:],
                                                       homeURL: URL(filePath: #"C:\Users\dana"#, directoryHint: .isDirectory),
                                                       fileExists: { $0.contains("agent") }),
                       ["--append-system-prompt", #"C:\Users\dana\.pi\agent\APPEND_SYSTEM.md"#, "--append-system-prompt", "words"])
    }

    func testAnAccountsPluginListIsReadWithEitherLineEnd() throws {
        for end in ["\n", "\r\n"] {
            XCTAssertEqual(try ClaudeAccountPlugins.plugins(fromListOutput: "[]" + end), [])
            let listed = ["Checking…", "[", #"  {"id": "notes@shop", "scope": "user", "enabled": true}"#, "]", ""].joined(separator: end)
            XCTAssertEqual(try ClaudeAccountPlugins.plugins(fromListOutput: listed).map(\.id), ["notes@shop"])
        }
    }

    func testGrokKeepsItsSignInInTheUserFolder() {
        XCTAssertEqual(HarnessAccountBroker.grokHome(environment: ["USERPROFILE": #"C:\Users\dana"#])?.nativePath, #"C:\Users\dana\.grok"#)
        XCTAssertEqual(HarnessAccountBroker.grokHome(environment: ["GROK_HOME": #"D:\grok"#, "USERPROFILE": #"C:\Users\dana"#])?.nativePath,
                       #"D:\grok"#)
        XCTAssertNil(HarnessAccountBroker.grokHome(environment: [:]))
    }

    func testAntigravityFoldersAreReadHoweverTheyAreWritten() {
        let written = #"["file:///c%3A/Work/App", "file:///C:/Work/App", "file://server/share/app", "https://example.com/a"]"#
        XCTAssertEqual(AntigravityConversationStore.folders(in: written).map(\.nativePath),
                       [#"c:\Work\App"#, #"C:\Work\App"#, #"\\server\share\app"#])
    }

    private static func place(of input: CodexUserInput) -> URL? {
        switch input {
        case let .localImage(url, _), let .localAudio(url), let .skill(_, url), let .mention(_, url): url
        default: nil
        }
    }
}
