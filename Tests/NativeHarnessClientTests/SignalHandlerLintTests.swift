import Foundation
import XCTest

final class SignalHandlerLintTests: XCTestCase {
    private static let closurePassedToSignal = try! NSRegularExpression(
        pattern: #"(?<![\w.])signal\s*\(\s*[^(),\n]+(?:\)\s*\{|,\s*\{)"#
    )

    private static func passesClosureToSignal(_ text: String) -> Bool {
        closurePassedToSignal.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    func testTopLevelCodeHandsSignalNoClosure() throws {
        let root = WindowlessRender.repositoryRoot
        let files = try ["Sources", "Apps"].flatMap { folder -> [URL] in
            let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: root.appending(path: folder),
                                                                          includingPropertiesForKeys: nil))
            return enumerator.compactMap { $0 as? URL }.filter { $0.lastPathComponent == "main.swift" }
        }
        XCTAssertTrue(files.contains { $0.path.hasSuffix("YardletBrowserHost/main.swift") })
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            XCTAssertFalse(
                Self.passesClosureToSignal(text),
                "\(file.path) passes a closure to signal(). Top-level code is on the main actor, so the closure traps "
                    + "when the signal arrives on another thread; use SIG_IGN with DispatchSource.makeSignalSource, "
                    + "or a named global function."
            )
        }
    }

    func testTheRuleRecognizesClosures() {
        XCTAssertTrue(Self.passesClosureToSignal("signal(SIGTERM) { _ in }"))
        XCTAssertTrue(Self.passesClosureToSignal("signal(SIGINT, { _ in exit(0) })"))
        XCTAssertTrue(Self.passesClosureToSignal("    signal(number) { _ = kill(program, $0) }"))
        XCTAssertFalse(Self.passesClosureToSignal("signal(SIGTERM, SIG_IGN)"))
        XCTAssertFalse(Self.passesClosureToSignal("signal(number, forward)"))
        XCTAssertFalse(Self.passesClosureToSignal("finished.signal()"))
    }
}
