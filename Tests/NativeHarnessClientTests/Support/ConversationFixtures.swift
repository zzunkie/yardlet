#if DEBUG
import Foundation
import XCTest
@testable import NativeHarnessClient

enum ConversationFixtures {
    static let workspace = URL(filePath: "/tmp/yardlet-conversation-fixture", directoryHint: .isDirectory)

    static func codexTimeline(workspaceURL: URL = workspace) -> CodexTaskState {
        VisualFixtureScenario.makeCodexPresentationState(workspaceURL: workspaceURL)
    }

    static func conversation(workspaceURL: URL = workspace) -> VisualFixtureScenario {
        VisualFixtureScenario.makeConversation(workspaceURL: workspaceURL, initialTaskSurface: nil)
    }

    static func harnessTranscripts(workspaceURL: URL = workspace) -> VisualFixtureScenario {
        VisualFixtureScenario.makeHarnessTranscripts(workspaceURL: workspaceURL)
    }

    static func completedTranscript(
        for harness: HarnessKind, file: StaticString = #filePath, line: UInt = #line
    ) throws -> [TranscriptEntry] {
        let descriptor = try XCTUnwrap(HarnessCatalog.builtIns.first { $0.id == harness },
                                       "\(harness) is not a built-in harness", file: file, line: line)
        return VisualFixtureScenario.completedHarnessTranscript(for: descriptor)
    }
}
#endif
