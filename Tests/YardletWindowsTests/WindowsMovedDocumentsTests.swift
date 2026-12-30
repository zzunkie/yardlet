import Foundation
import XCTest
@testable import NativeHarnessClient

private final class RefusingFileManager: FileManager, @unchecked Sendable {
    private let code: CocoaError.Code

    init(_ code: CocoaError.Code) {
        self.code = code
        super.init()
    }

    override func createDirectory(at url: URL, withIntermediateDirectories createIntermediates: Bool,
                                  attributes: [FileAttributeKey: Any]? = nil) throws {
        throw CocoaError(code)
    }
}

final class WindowsMovedDocumentsTests: XCTestCase {
    private let home = URL(filePath: "C:/Users/someone", directoryHint: .isDirectory)
    private let cloud = URL(filePath: "C:/Users/someone/OneDrive/문서", directoryHint: .isDirectory)

    private func paths(_ urls: [URL]) -> [String] { urls.map(\.nativePath) }

    func testNewChatsGoWhereWindowsKeepsDocuments() {
        let cloud = cloud
        let moved: PersonalFolder.Places = { folder, _ in folder == .documents ? cloud : nil }
        XCTAssertEqual(ChatWorkspaces.yardletRoot(home: home, moved: moved).nativePath,
                       "C:\\Users\\someone\\OneDrive\\문서\\Yardlet")
        XCTAssertEqual(Array(paths(ChatWorkspaces.roots(home: home, moved: moved)).prefix(4)), [
            "C:\\Users\\someone\\OneDrive\\문서\\Yardlet", "C:\\Users\\someone\\OneDrive\\문서\\Codex",
            "C:\\Users\\someone\\Documents\\Yardlet", "C:\\Users\\someone\\Documents\\Codex"
        ])
        XCTAssertEqual(paths(PersonalFolder.desktop.places(home: home, moved: moved)), ["C:\\Users\\someone\\Desktop"])
    }

    func testAFolderThatMovedWithDocumentsIsFoundAgain() {
        let cloud = cloud, home = home
        let moved: PersonalFolder.Places = { folder, _ in folder == .documents ? cloud : nil }
        func place(of path: String, _ places: @escaping PersonalFolder.Places) -> String? {
            PersonalFolder.movedPlace(of: URL(filePath: path, directoryHint: .isDirectory), home: home, moved: places)?.nativePath
        }
        XCTAssertEqual(place(of: "C:/Users/someone/Documents/Yardlet/2026-12-17/new-chat", moved),
                       "C:\\Users\\someone\\OneDrive\\문서\\Yardlet\\2026-12-17\\new-chat")
        XCTAssertEqual(place(of: "C:/users/SOMEONE/documents", moved), "C:\\Users\\someone\\OneDrive\\문서")
        for path in ["C:/Users/someone/Desktop/shop", "C:/src/shop", "C:/Users/someone/Documents2/shop",
                     "C:/Users/someone/OneDrive/문서/Yardlet"] {
            XCTAssertNil(place(of: path, moved), path)
        }
        XCTAssertNil(place(of: "C:/Users/someone/Documents/shop") { _, _ in nil })
        let below: PersonalFolder.Places = { folder, home in home.appending(path: folder.rawValue + "/Kept") }
        XCTAssertNil(place(of: "C:/Users/someone/Documents/Kept/shop", below))
    }

    func testAnUnmovedOrUnknownFolderIsNamedOnce() {
        let usual = home.appending(path: "documents", directoryHint: .isDirectory)
        for moved in [{ _, _ in nil }, { _, _ in usual }] as [PersonalFolder.Places] {
            XCTAssertEqual(paths(PersonalFolder.documents.places(home: home, moved: moved)), ["C:\\Users\\someone\\Documents"])
            XCTAssertEqual(ChatWorkspaces.yardletRoot(home: home, moved: moved).nativePath,
                           "C:\\Users\\someone\\Documents\\Yardlet")
        }
    }

    func testARefusedChatFolderNamesTheProtection() throws {
        let documents = FileManager.default.temporaryDirectory
        func refusal(_ code: CocoaError.Code, in documents: URL) -> (any Error)? {
            do {
                _ = try ChatWorkspaces.makeFolder(in: documents.appending(path: "Yardlet"), fileManager: RefusingFileManager(code))
                return nil
            } catch { return error }
        }
        for code in [CocoaError.Code.fileNoSuchFile, .fileWriteNoPermission] {
            XCTAssertTrue(refusal(code, in: documents) is ChatFolderRefused)
        }
        XCTAssertEqual((refusal(.fileWriteOutOfSpace, in: documents) as? CocoaError)?.code, .fileWriteOutOfSpace)
        let gone = documents.appending(path: "gone-\(UUID().uuidString)")
        XCTAssertEqual((refusal(.fileNoSuchFile, in: gone) as? CocoaError)?.code, .fileNoSuchFile)
    }

    func testAnotherHomeNeverGetsThePersonsFolders() {
        for folder in PersonalFolder.allCases {
            XCTAssertNil(WindowsKnownFolders.place(of: folder, home: home.appending(path: "nobody")))
        }
    }

    func testAChatStaysAChatWhereverDocumentsWas() {
        for path in ["D:/Papers/Yardlet/2026-12-17/new-chat", "C:/Users/someone/OneDrive/문서/Yardlet/2026-12-17/new-chat-2",
                     "D:/Papers/Codex/2026-10-09/new-chat/notes", "C:/Users/someone/Documents/Yardlet/2026-12-17/plan"] {
            XCTAssertTrue(ChatWorkspaces.isChat(URL(filePath: path), home: home), path)
        }
        for path in ["D:/Papers/Yardlet/2026-12-17", "D:/Papers/Yardlet/2026-12-17/new-chatter", "D:/Papers/Yardlet/app/new-chat",
                     "D:/Papers/Notes/2026-12-17/new-chat", "C:/src/yardlet"] {
            XCTAssertFalse(ChatWorkspaces.isChat(URL(filePath: path), home: home), path)
        }
    }
}
