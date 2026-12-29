import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsCopyDetailsTests: XCTestCase {
    private let entryID = UUID()

    private func row(output: String?) -> ConversationItem {
        let activity = HarnessActivity(id: "call", kind: "Bash", title: "Bash", detail: "ls", input: "ls -a", output: output)
        let entry = TranscriptEntry(id: entryID, createdAt: Date(timeIntervalSince1970: 0),
                                    content: .activity(activity, state: .running))
        var row = ConversationItem(
            id: "call", kind: .command(ConversationCommand(command: "ls", workingDirectory: nil, status: "running",
                                                           output: output, exitCode: nil, durationMilliseconds: nil)),
            phase: .running, source: .transcript(entry))
        row.details = ConversationActivityProjection.hasCopyDetails(activity) ? .ofSource : nil
        return row
    }

    func testARowCopiesTheWordsOfItsCallAndIsDrawnAgainWhenTheyChange() {
        XCTAssertEqual(row(output: "one").copyDetails, "Bash\nls -a\none")
        XCTAssertEqual(row(output: "one"), row(output: "one"))
        XCTAssertNotEqual(row(output: "one"), row(output: "two"))
        XCTAssertTrue(row(output: "one").differsOnlyInOutput(from: row(output: "one\ntwo")))
        var plain = row(output: "one")
        plain.copyDetails = "Bash\nls -a\none"
        XCTAssertEqual(plain, row(output: "one"))
        plain.copyDetails = nil
        XCTAssertFalse(plain.hasCopyDetails)
        XCTAssertNotEqual(plain, row(output: "one"))
        XCTAssertFalse(ConversationActivityProjection.hasCopyDetails(HarnessActivity(id: "empty", kind: "", title: "")))
    }

    func testACodexRowOffersItsDetailsExactlyWhenThereAreSome() {
        func command(_ words: String, output: String?, exitCode: Int64? = nil) -> CodexItemContent {
            .commandExecution(CodexCommandItem(
                command: words, workspacePath: "", status: "completed", aggregatedOutput: output, exitCode: exitCode,
                durationMilliseconds: nil, processID: nil, source: nil, actions: []))
        }
        func image(_ result: String, path: String? = nil) -> CodexItemContent {
            .imageGeneration(CodexImageGenerationItem(status: "completed", result: result, revisedPrompt: nil, savedPath: path,
                                                      failure: nil))
        }
        let contents: [(CodexItemContent, Bool)] = [
            (command("swift test", output: "green", exitCode: 0), true), (command(" ", output: "\n"), false),
            (command("", output: nil), false), (command("", output: nil, exitCode: 1), true),
            (command("", output: " \n words"), true), (image(""), false), (image("", path: "a.png"), true), (image("aGk="), true),
            (.plan(text: " "), false), (.plan(text: "Plan"), true), (.reasoning(summary: [], content: []), true),
            (.contextCompaction, true), (.imageView(path: ""), false),
        ]
        for (content, isOffered) in contents {
            let item = CodexItemState(id: "item", lifecycle: .completed, startedAt: nil, completedAt: nil, content: content, raw: .null)
            XCTAssertEqual(CodexWorkSurfaceProjection.hasItemHandoff(for: item), isOffered, "\(content)")
            XCTAssertEqual(CodexWorkSurfaceProjection.itemHandoff(for: item, turnID: "turn") != nil, isOffered, "\(content)")
        }
    }
}
