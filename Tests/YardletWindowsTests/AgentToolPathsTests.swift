import Foundation
import WinSDK
import XCTest
@testable import NativeHarnessClient
@testable import YardletAgentTools
@testable import YardletRemote

final class AgentToolPathsTests: XCTestCase {
    private var workspace = URL(filePath: "/")

    override func setUp() async throws {
        workspace = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appending(path: "tool paths \(Foundation.UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try Data("one".utf8).write(to: workspace.appending(path: "a.txt"))
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: workspace)
    }

    private var bash: String {
        let whole = workspace.nativePath.replacingOccurrences(of: "\\", with: "/")
        return "/" + whole.prefix(1).lowercased() + whole.dropFirst(2)
    }

    private func missingDrive() throws -> String {
        try XCTUnwrap("ABDEFGHIJKLMNOPQRSTUVWXYZ".map(String.init).first {
            RemoteFileReader.drivePath(ofShellPath: "/\($0)/work") == nil
        }).lowercased()
    }

    @MainActor
    func testAFolderNamedAsGitBashNamesItIsAFolder() throws {
        for path in ["/c/work/shop", "/c", #"C:\work\shop"#, "C:/work/shop", "~/work"] {
            XCTAssertTrue(AppModel.isSessionToolPath(path), path)
        }
        XCTAssertEqual(AppModel.sessionToolPath("/c"), "C:/")
        let missing = "/\(try missingDrive())/work"
        for path in ["shop", "/tmp/work", missing] { XCTAssertFalse(AppModel.isSessionToolPath(path), path) }
        for path in ["/tmp/work", #"\work"#, missing] {
            XCTAssertEqual(AppModel.sessionToolPathWithoutADrive(path)?.contains(#"C:\Users"#), true, path)
        }
        XCTAssertNil(AppModel.sessionToolPathWithoutADrive("shop"))
    }

    func testASuggestedTaskStartsInTheFolderGitBashNames() throws {
        func suggested(_ folder: String) -> Result<TaskSuggestionToolCall.Suggestion, TaskSuggestionToolCall.SuggestionError> {
            TaskSuggestionToolCall.suggestion(from: .object(["prompt": .string("Look"), "cwd": .string(folder)]))
        }
        XCTAssertEqual(try suggested("/c/work/shop").get().cwd, #"C:\work\shop"#)
        XCTAssertEqual(try suggested("C:/work/shop").get().cwd, "C:/work/shop")
        XCTAssertEqual(suggested("/c/work/../shop"), .failure(.cwdDotSegment))
        XCTAssertEqual(suggested("/tmp/shop"), .failure(.cwdNotAbsolute("/tmp/shop")))
        XCTAssertTrue(TaskSuggestionToolCall.SuggestionError.cwdNotAbsolute("/tmp/shop").message.contains("with its drive"))
    }

    func testThePanelOpensAFileGitBashNames() throws {
        let page = workspace.appending(path: "a.txt")
        XCTAssertEqual(try BrowserURLPolicy.resolve(bash + "/a.txt"), URL(filePath: page.nativePath).absoluteString)
        XCTAssertEqual(try BrowserURLPolicy.resolve("file:///c/work/a%20b.html?x=1#top"), "file:///C:/work/a%20b.html?x=1#top")
        for address in ["file:///C:/work/a.html", "https://example.test/c/work", "file:///\(try missingDrive())/work"] {
            XCTAssertEqual(try BrowserURLPolicy.resolve(address), address)
        }
        XCTAssertTrue(BrowserURLPolicy.looksLikeAddress("/c/work/a b.html"))
        XCTAssertFalse(BrowserURLPolicy.looksLikeAddress("/tmp/a b.html"))
        XCTAssertFalse(BrowserSearchSuggestService.mayAsk(about: "/c/work/secret plan.html"))
    }

    func testAFileGitBashNamesIsUploadedAndAttached() throws {
        let file = bash + "/a.txt"
        let uploaded = try BrowserAgentWorkspaceFile.resolve(file, roots: [workspace], mode: .open)
        XCTAssertEqual(try Data(contentsOf: URL(filePath: uploaded)), Data("one".utf8))
        let attached = try GmailAttachmentFiles.load([file], roots: [workspace])
        XCTAssertEqual(attached.map(\.filename), ["a.txt"])
        XCTAssertEqual(attached.map(\.data), [Data("one".utf8)])
        XCTAssertEqual(GmailAttachmentFiles.describe([file]).map(\.size), [3])
        XCTAssertThrowsError(try BrowserAgentWorkspaceFile.resolve("/c/Windows/win.ini", roots: [workspace], mode: .open))
        XCTAssertThrowsError(try GmailAttachmentFiles.resolve("/c/Windows/win.ini", roots: [workspace]))
        let hidden = workspace.appending(path: ".tasks/one", directoryHint: .isDirectory)
        XCTAssertTrue(GoogleWorkspaceMCPBridge.isVisibleInput(bash + "/.tasks/one/a.txt", under: [hidden]))
        XCTAssertFalse(GoogleWorkspaceMCPBridge.isVisibleInput(bash + "/.tasks/one/a.txt", under: [workspace]))
    }

    @MainActor
    func testTheTemporaryFolderOfGitBashIsTheOneOfWindows() throws {
        let shelled = "/tmp/" + workspace.lastPathComponent
        let file = shelled + "/a.txt"
        let real = try XCTUnwrap(RemoteFileReader.temporaryPath(ofShellPath: file))
        XCTAssertEqual(try Data(contentsOf: URL(filePath: real)), Data("one".utf8))
        XCTAssertNil(RemoteFileReader.temporaryPath(ofShellPath: shelled + "/missing.txt"))
        XCTAssertNil(RemoteFileReader.temporaryPath(ofShellPath: "/tmpfiles/a.txt"))
        XCTAssertNotNil(RemoteFileReader.temporaryPath(ofShellPath: "/tmp"))
        XCTAssertTrue(AppModel.isSessionToolPath(shelled))
        XCTAssertFalse(AppModel.isSessionToolPath(shelled + "/missing"))
        XCTAssertNotNil(AppModel.sessionToolPathWithoutADrive(shelled + "/missing"))

        let uploaded = try BrowserAgentWorkspaceFile.resolve(file, roots: [workspace], mode: .open)
        XCTAssertEqual(try Data(contentsOf: URL(filePath: uploaded)), Data("one".utf8))
        XCTAssertEqual(try GmailAttachmentFiles.load([file], roots: [workspace]).map(\.data), [Data("one".utf8)])
        XCTAssertThrowsError(try GmailAttachmentFiles.resolve(file, roots: [workspace.appending(path: "other")]))
        XCTAssertThrowsError(try BrowserAgentWorkspaceFile.resolve("/tmp/../" + workspace.lastPathComponent,
                                                                   roots: [workspace], mode: .open))
        let address = try XCTUnwrap(URL(string: try BrowserURLPolicy.resolve(file)))
        XCTAssertEqual(try Data(contentsOf: address), Data("one".utf8))
        XCTAssertTrue(BrowserURLPolicy.looksLikeAddress(file))
        let coded = "file:///tmp/" + workspace.lastPathComponent.replacingOccurrences(of: " ", with: "%20") + "/a.txt"
        XCTAssertEqual(try BrowserURLPolicy.resolve(coded), address.absoluteString)
        XCTAssertEqual(try BrowserURLPolicy.resolve(coded + "?x=1#top"), address.absoluteString + "?x=1#top")
        XCTAssertEqual(try BrowserURLPolicy.resolve(coded + ".missing"), coded + ".missing")
    }

    func testAFileClaudeNamesAsGitBashDoesIsTheSameFile() throws {
        let input = JSONValue.object(["file_path": .string("/c/work/a.swift"), "content": .string("one")])
        XCTAssertEqual(ClaudeEventProjector.fileChange(toolName: "Write", input: input)?.path, #"C:\work\a.swift"#)
        guard case let .write(path, _) = ClaudeProtocol.preview(toolName: "Write", input: input) else {
            return XCTFail("No preview")
        }
        XCTAssertEqual(path, #"C:\work\a.swift"#)

        func call(_ id: String, _ path: String) -> String {
            #"{"type":"assistant","timestamp":"2026-12-01T10:00:00.000Z","message":{"content":[{"type":"tool_use","id":"\#(id)","#
                + #""name":"Edit","input":{"file_path":"\#(path)"}}]}}"#
        }
        let done = #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"1"},"#
            + #"{"type":"tool_result","tool_use_id":"2"}]}}"#
        var touches = FileTouches()
        ClaudeFileTouchScanner.readLines(Data([call("1", "/c/work/a.swift"), call("2", #"C:\\work\\a.swift"#), done, ""]
            .joined(separator: "\n").utf8), into: &touches)
        XCTAssertEqual(touches.files.keys.sorted(), [#"C:\work\a.swift"#])
    }

    @MainActor
    func testATerminalsFolderIsNamedAsWindowsNamesIt() {
        XCTAssertEqual(AppModel.terminalFolder(URL(filePath: #"C:\work\shop"#, directoryHint: .isDirectory)), #"C:\work\shop"#)
        XCTAssertEqual(HarnessAdapterError.shown(-1_073_741_510), "0xC000013A")
    }

    func testARefusedConnectionSaysWhyInWindowsWords() throws {
        XCTAssertTrue("\(UnixSocketError.windows("send", DWORD(ERROR_NO_SYSTEM_RESOURCES)))".hasSuffix("(1450)"))
        XCTAssertFalse("\(UnixSocketError.windows("send", DWORD(ERROR_NO_SYSTEM_RESOURCES)))".contains("Unknown error"))
        let endpoint = WindowsNamedPipe.endpoint(prefix: "Yardlet-test-")
        var descriptor: PSECURITY_DESCRIPTOR?
        XCTAssertTrue("D:P(D;;GA;;;WD)".withCString(encodedAs: UTF16.self) {
            ConvertStringSecurityDescriptorToSecurityDescriptorW($0, 1, &descriptor, nil)
        })
        defer { LocalFree(descriptor) }
        var attributes = SECURITY_ATTRIBUTES(nLength: DWORD(MemoryLayout<SECURITY_ATTRIBUTES>.size),
                                             lpSecurityDescriptor: descriptor, bInheritHandle: false)
        let pipe = endpoint.withCString(encodedAs: UTF16.self) {
            CreateNamedPipeW($0, DWORD(PIPE_ACCESS_DUPLEX), DWORD(PIPE_TYPE_BYTE), 1, 64, 64, 0, &attributes)
        }
        XCTAssertNotEqual(pipe, INVALID_HANDLE_VALUE)
        defer { CloseHandle(pipe) }
        XCTAssertThrowsError(try WindowsNamedPipe.exchange(path: endpoint, request: Data("x".utf8), timeout: 2,
                                                           maximumReplyLength: 64)) { error in
            XCTAssertEqual(error as? UnixSocketError, .windows("connect", DWORD(ERROR_ACCESS_DENIED)))
            XCTAssertTrue("\(error)".contains("administrator"), "\(error)")
            XCTAssertEqual((error as? UnixSocketError)?.retry, .no)
        }
    }

    func testTheToolsNameWhatThisComputerHas() throws {
        let instructions = AgentToolCatalog.serverInstructions(services: [])
        XCTAssertTrue(instructions.contains("Windows Hello"))
        XCTAssertFalse(instructions.contains("Touch ID"))
        let all = AgentToolCatalog.browserTools + CodeModeToolCatalog.tools
        for tools in [all, all.map { AntigravityCompactTools.compact($0) }] {
            let search = try XCTUnwrap(tools.first { $0.name == CodeModeToolCatalog.searchTools })
            XCTAssertFalse("\(search)".contains("simulator"))
            let press = try XCTUnwrap(tools.first { $0.name == AgentToolCatalog.pressKey })
            XCTAssertTrue(press.description.contains("ControlOrMeta+a"))
        }
    }
}
