import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsContextBundleTests: XCTestCase {
    private func changed(_ files: [String]) -> [String] {
        ContextBundleBuilder.build(from: [TranscriptEntry(content: .user(text: "Update the files."))],
                                   additionalChangedFiles: files).changedFiles
    }

    func testAFileOnAnotherComputerKeepsBothSlashesItsPathBeginsWith() {
        XCTAssertEqual(changed(["//server/share/work/./a.swift", #"\\server\share\b.swift"#]),
                       ["//server/share/work/a.swift", #"\\server\share\b.swift"#])
        XCTAssertEqual(ContextBundleBuilder.lexicallyNormalizedPath("/a//b.swift"), "/a/b.swift")
    }

    func testOneFileWrittenInSeveralWaysIsListedOnce() {
        XCTAssertEqual(changed([#"C:\work\a.swift"#, "C:/work/a.swift", "/c/work/a.swift", "c:/Work/A.swift", "C:/work/b.swift"]),
                       [#"C:\work\a.swift"#, "C:/work/b.swift"])
    }
}
