import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient

@MainActor
final class NewRequestRenderTests: XCTestCase {
    private static let widths: [(name: String, width: CGFloat)] = [("normal", 760), ("narrow", 440)]
    private let workspace = URL(filePath: "/Users/someone/Desktop/workspace/yardlet-sandbox")

    override func tearDown() async throws {
        NewDesign.isOn = false
        ThemeResolution.invalidate()
    }

    func testTheNewRequestCardsDraw() throws {
        guard let output = ProcessInfo.processInfo.environment["YARDLET_DESIGN_SHOTS"].map({ URL(filePath: $0) }) else {
            throw XCTSkip("Set YARDLET_DESIGN_SHOTS to a folder to draw the request cards")
        }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let language = ProcessInfo.processInfo.environment["YARDLET_SHOT_LANGUAGE"] ?? "en"
        for isOn in [true, false] {
            NewDesign.isOn = isOn
            ThemeResolution.invalidate()
            for scene in scenes() where isOn || scene.drawsOff {
                for (widthName, width) in Self.widths {
                    for appearance in WindowlessRender.Appearance.allCases {
                        let size = NSSize(width: width, height: scene.height)
                        let host = WindowlessRender.Host(
                            scene.view
                                .environment(\.transcriptWorkspaceURL, workspace)
                                .environment(\.colorScheme, appearance.colorScheme)
                                .environment(\._accessibilityReduceMotion, true)
                                .environment(\._accessibilityReduceTransparency, true)
                                .frame(width: size.width, height: size.height, alignment: .bottom)
                                .background(ParityTheme.canvas),
                            size: size, appearance: appearance, alpha: 0)
                        defer { host.close() }
                        host.settle(passes: 10)
                        let name = "\(isOn ? "on" : "off")-\(scene.name)-\(language)-\(widthName)-\(appearance.suffix).png"
                        try WindowlessRender.writePNG(host.capture().bitmap, to: output.appending(path: name))
                    }
                }
            }
        }
    }

    private struct Scene {
        let name: String
        var height: CGFloat = 560
        var drawsOff = true
        let view: AnyView
    }

    private func scenes() -> [Scene] {
        let bash: JSONValue = .object([
            "command": .string("swift test --filter CalculatorTests && git status"),
            "description": .string("Run the calculator tests")
        ])
        let edit: JSONValue = .object([
            "file_path": .string(workspace.appending(path: "calc.py").path(percentEncoded: false)),
            "old_string": .string("def add(a, b):\n    return a - b"),
            "new_string": .string("def add(a, b):\n    return a + b")
        ])
        let sessionAllow = PermissionRequestAction(
            id: "allow_session", label: L10n.format("Allow and switch to %@ mode for this session", L10n.string("Accept edits")),
            decision: .allow, kind: "allow_session")
        let acpActions = [
            PermissionRequestAction(id: "allow-once", label: "Allow once", decision: .allow, kind: "allow_once"),
            PermissionRequestAction(id: "allow-always", label: "Always allow", decision: .allow, kind: "allow_always"),
            PermissionRequestAction(id: "reject-once", label: "Reject", decision: .deny, kind: "reject_once"),
            PermissionRequestAction(id: "reject-always", label: "Always reject", decision: .deny, kind: "reject_always")
        ]
        let questions: [PermissionQuestion] = [
            PermissionQuestion(question: "Which checks should run before release?", header: "Checks",
                               options: [.init(label: "Unit tests", description: "Fast, about a minute"),
                                         .init(label: "UI tests", description: "Slower, opens simulators"),
                                         .init(label: "Lint")],
                               allowsMultipleSelections: true),
            PermissionQuestion(question: "Where should the notes go?", header: "Notes",
                               options: [.init(label: "CHANGELOG.md"), .init(label: "Release page")],
                               allowsMultipleSelections: false)
        ]
        let plan = """
        ## Fix the calculator
        1. Change `add` in `calc.py` to return `a + b`.
        2. Add a test for negative numbers in `test_calc.py`.
        3. Run the whole suite and fix anything else that fails.
        4. Update the README's example output.
        5. Note the fix in CHANGELOG.md.
        """
        return [
            transcript("claude-command", .claudeCode, permission("bash", name: "Bash", input: bash, actions:
                ClaudePermissionSuggestions.actions(for: ClaudePermissionSuggestionOffer(action: sessionAllow, updates: [])))),
            transcript("claude-edit", .claudeCode, permission("edit", name: "Edit", input: edit)),
            transcript("claude-questions", .claudeCode,
                       PermissionRequest(id: "ask", title: "AskUserQuestion", detail: nil, command: nil,
                                         structured: .questions(questions)), height: 640),
            transcript("claude-plan", .claudeCode,
                       PermissionRequest(id: "plan", title: "ExitPlanMode", detail: nil, command: nil,
                                         structured: .plan(plan)), height: 600),
            transcript("antigravity-command", .antigravityCLI,
                       permission("acp", name: "Run command", input: bash, actions: acpActions)),
            transcript("cursor-command", .cursorAgent, permission("cursor", name: "Shell", input: bash)),
            transcript("claude-closed", .claudeCode, permission("gone", name: "Bash", input: bash), state: .expired,
                       height: 260),
            Scene(name: "codex-plan", height: 260, drawsOff: true, view: AnyView(
                CodexImplementPlanPrompt(onImplement: {})
                    .environment(\.answerCodexQuestion, { _ in })
                    .padding(16))),
            Scene(name: "codex-plan-question", height: 640, view: AnyView(
                ConversationTimeline(source: .codex(planQuestions(), workspaceURL: workspace, historySelection: nil),
                                     actions: ConversationActions())
                    .environment(\.answerCodexQuestion, { _ in }))),
            Scene(name: "composer-wait", height: 300, drawsOff: false, view: AnyView(composerHints))
        ]
    }

    private func planQuestions() -> CodexTaskState {
        let decoder = CodexTaskDecoder()
        let text = """
        Before I plan, two questions.

        :::question_for_user{recommend=1}

        ### Who should try the pilot first?

        Pick the group that will give feedback fastest.

        1. **Our support team**
           _They see the most tickets._

        2. **Invited customers**

        :::

        :::question_for_user{}

        ### Where should keyboard focus land when you return?

        1. **Where you left it**
        2. **In the composer**

        :::
        """
        var thread = decoder.thread(from: .object(["id": .string("thread-questions")]))!
        var turn = decoder.turn(from: .object(["id": .string("turn-q"), "status": .string("completed"),
                                               "items": .array([])]), fallbackID: "turn-q")!
        turn.items = [
            decoder.item(from: .object([
                "id": .string("u1"), "type": .string("userMessage"),
                "content": .array([.object(["type": .string("text"), "text": .string("Plan the pilot")])])
            ]), fallbackID: "u1", lifecycle: .completed),
            decoder.item(from: .object([
                "id": .string("a1"), "type": .string("agentMessage"), "text": .string(text),
                "phase": .string("final_answer")
            ]), fallbackID: "a1", lifecycle: .completed)
        ]
        thread.turns = [turn]
        return CodexTaskState(thread: thread)
    }

    private var composerHints: some View {
        VStack(spacing: 12) {
            ForEach([ApprovalWaitSend.declinesAndSteers, .declinesAndDeliversNextStep, .declinesAndStopsTurn,
                     .mustAnswerFirst], id: \.self) { wait in
                VStack(alignment: .leading, spacing: 0) {
                    DesignApprovalWaitHint(hasText: true, send: { wait })
                    Text(verbatim: "Use the other folder instead")
                        .padding(.horizontal, 15)
                        .padding(.vertical, 10)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .modifier(DesignComposerSurface(isFocused: true, accentBorder: false))
            }
        }
        .padding(16)
    }

    private func permission(_ id: String, name: String, input: JSONValue,
                            actions: [PermissionRequestAction] = []) -> PermissionRequest {
        PermissionRequest(id: id, title: name, detail: input["description"]?.stringValue,
                          command: input["command"]?.stringValue, actions: actions, toolCallID: "tool-\(id)",
                          preview: ClaudeProtocol.preview(toolName: name, input: input))
    }

    private func transcript(_ name: String, _ harness: HarnessKind, _ request: PermissionRequest,
                            state: TranscriptPermissionState = .pending, height: CGFloat = 560) -> Scene {
        let entries = [
            TranscriptEntry(content: .user(text: "Fix the calculator tests and get the release ready")),
            TranscriptEntry(content: .permission(request, state: state))
        ]
        let claude = harness == .claudeCode
        let actions = ConversationActions(decide: { _, _ in }, chooseOption: { _, _ in }, answer: { _, _ in },
                                          planProceed: claude ? .claude : nil,
                                          proceedPlan: claude ? { _, _ in } : nil, takesDenialReasons: claude)
        return Scene(name: name, height: height, view: AnyView(
            TaskConversationView(harness: harness, workspaceURL: workspace, entries: entries,
                                 sessionStatus: state == .pending ? .waitingForApproval : .ready, actions: actions)))
    }
}
