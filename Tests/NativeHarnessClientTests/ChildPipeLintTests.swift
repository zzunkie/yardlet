import Foundation
import XCTest

final class ChildPipeLintTests: XCTestCase {
    func testPipesOfOtherProgramsAreMadeForThem() throws {
        let root = WindowlessRender.repositoryRoot.appending(path: "Sources/NativeHarnessClient")
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        let onlyMacOrLinux = ["/Platform/macOS/", "/Platform/Linux/", "/Development/", "/Views/"]
        let files = enumerator.compactMap { $0 as? URL }.filter { file in
            file.pathExtension == "swift" && !onlyMacOrLinux.contains { file.path.contains($0) }
        }
        XCTAssertTrue(files.contains { $0.lastPathComponent == "ChildInputPipe.swift" })
        for file in files where file.lastPathComponent != "ChildInputPipe.swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            XCTAssertNil(
                text.range(of: #"\bPipe\(\)"#, options: .regularExpression),
                "\(file.path) makes a pipe with Pipe(). On Windows every program started meanwhile keeps such a pipe open, so the "
                    + "answer never ends. Use Pipe.childInput() or Pipe.childOutput()."
            )
        }
    }
}
