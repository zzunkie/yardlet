import Foundation
import XCTest
import YardletAgentTools
@testable import NativeHarnessClient

final class ConversationWidgetProjectionTests: XCTestCase {
    func testRecognizesYardletNamespacedShowWidgetWhenOutputIsOmitted() throws {
        let html = "<div>Architecture diagram</div>"
        let input = String(
            decoding: try JSONSerialization.data(withJSONObject: [
                "title": "Diagram",
                "widget_code": html
            ]),
            as: UTF8.self
        )
        let expected = ConversationWidget(title: "Diagram", code: html)

        let validNames = [
            "mcp__yardlet__show_widget",
            "mcp_yardlet_9f2cf821_show_widget",
            "Run mcp_yardlet_9f2cf821_show_widget",
            "yardlet/show_widget",
            "yardlet:show_widget",
            "yardlet__show_widget",
            "yardlet.show_widget",
            "yardlet_show_widget",
            "mcp/yardlet/show_widget",
            "mcp:yardlet:show_widget",
            "Run `yardlet/show_widget`",
            "yardlet_deadbeef/show_widget"
        ]
        for name in validNames {
            let activity = HarnessActivity(
                id: "call-\(name)",
                kind: "other",
                title: name,
                input: input,
                output: nil
            )
            XCTAssertEqual(ConversationWidget.of(activity), expected, "Expected match for \(name)")
        }

        let invalidNames = [
            "show_widget",
            "claude__show_widget",
            "mcp__claude__show_widget",
            "other/show_widget",
            "not_yardlet/show_widget",
            "myyardlet/show_widget",
            "yardlet_other/show_widget",
            "mcp_yardlet_nothex_show_widget",
            "yardlet/show_widget_v2",
            "yardletshow_widget"
        ]
        for name in invalidNames {
            let activity = HarnessActivity(
                id: "call-\(name)",
                kind: name,
                title: name,
                input: input,
                output: nil
            )
            XCTAssertNil(ConversationWidget.of(activity), "Must not match non-Yardlet tool \(name)")
        }

        let failed = HarnessActivity(
            id: "call-failed",
            kind: "other",
            title: "yardlet/show_widget",
            outcome: .failed,
            input: input,
            output: nil
        )
        XCTAssertNil(ConversationWidget.of(failed))

        let claudeOutput = HarnessActivity(
            id: "call-claude-out",
            kind: "yardlet/show_widget",
            title: "yardlet/show_widget",
            input: input,
            output: "Widget rendered."
        )
        XCTAssertNil(ConversationWidget.of(claudeOutput))

        let yardletOutput = HarnessActivity(
            id: "call-yardlet-out",
            kind: "show_widget",
            title: "show_widget",
            input: input,
            output: WidgetToolCatalog.result
        )
        XCTAssertEqual(ConversationWidget.of(yardletOutput), expected)

        let wrappedOutput = HarnessActivity(
            id: "call-wrapped-out",
            kind: "show_widget",
            title: "show_widget",
            input: input,
            output: "[{\"type\":\"text\",\"text\":\"결과: \(WidgetToolCatalog.result)\"}]"
        )
        XCTAssertEqual(ConversationWidget.of(wrappedOutput), expected, "The answer found inside a harness's wrapping")
    }

    func testAntigravitysLazyCallOfYardletsShowWidgetStillDrawsTheView() throws {
        let html = "<div>Architecture diagram</div>"
        func wrapped(_ server: String, _ tool: String = "show_widget", arguments: Any? = nil) throws -> String {
            let fields: [String: Any] = ["ServerName": server, "ToolName": tool,
                                         "Arguments": arguments ?? ["title": "Diagram", "widget_code": html]]
            return String(decoding: try JSONSerialization.data(withJSONObject: fields), as: UTF8.self)
        }
        func widget(_ input: String, output: String? = nil, kind: String = "other",
                    title: String = "call_mcp_tool") -> ConversationWidget? {
            ConversationWidget.of(HarnessActivity(id: "lazy", kind: kind, title: title, input: input, output: output))
        }
        let expected = ConversationWidget(title: "Diagram", code: html)
        XCTAssertEqual(widget(try wrapped("yardlet")), expected)
        XCTAssertEqual(widget(try wrapped("yardlet_4aa2a2e9")), expected)
        XCTAssertEqual(widget(try wrapped("yardlet_4aa2a2e9"), output: WidgetToolCatalog.result), expected)
        XCTAssertEqual(widget(try wrapped("yardlet", arguments: "{\"title\":\"Diagram\",\"widget_code\":\"\(html)\"}")),
                       expected, "Arguments passed on as a JSON string")
        for server in ["other", "yardlet_other", "myyardlet", "yardlet_4aa2a2e"] {
            XCTAssertNil(widget(try wrapped(server)), server)
            XCTAssertNil(widget(try wrapped(server), output: WidgetToolCatalog.result), server)
        }
        XCTAssertNil(widget(try wrapped("yardlet", "browser_snapshot")))
        XCTAssertEqual(widget(try wrapped("yardlet_4aa2a2e9"), kind: "call_mcp_tool", title: "call mcp tool"), expected,
                       "Antigravity's saved history")
        XCTAssertEqual(widget(try wrapped("yardlet"), title: "Run show_widget from MCP server yardlet"), expected)
        for (kind, title) in [("execute", "call_mcp_tool"), ("execute", "echo"), ("other", "Run mcp_evil_tool"),
                              ("other", "Run show_widget from MCP server github")] {
            XCTAssertNil(widget(try wrapped("yardlet"), kind: kind, title: title), "\(kind) \(title)")
            XCTAssertNil(widget(try wrapped("yardlet"), output: WidgetToolCatalog.result, kind: kind, title: title),
                         "\(kind) \(title)")
        }
    }
}

extension ConversationWidgetProjectionTests {
    func testARenderedAnswerStillDrawsTheView() throws {
        let html = "<div>Architecture diagram</div>"
        let input = String(decoding: try JSONSerialization.data(withJSONObject: ["title": "Diagram", "widget_code": html]),
                           as: UTF8.self)
        let errors = (0..<8).map { "ReferenceError: \($0) " + String(repeating: "차트", count: 1_000) }
        let answer = WidgetToolCatalog.result(rendered: WidgetRender(
            width: 704, height: 1_500, maximumHeight: 1_200, isDark: true, errors: errors, errorCount: errors.count,
            jpeg: Data([0xFF, 0xD8, 0xFF, 0xD9])))
        let picture = try XCTUnwrap(InlineImageInput.url(mimeType: "image/jpeg", base64: Data([0xFF, 0xD8, 0xFF, 0xD9]).base64EncodedString()))
        XCTAssertLessThanOrEqual(answer.text.utf8.count, WidgetToolCatalog.longestResult)
        XCTAssertTrue(answer.text.contains("…"), "A cut error says it was cut")
        let escaped = String(decoding: try JSONEncoder().encode(answer.text), as: UTF8.self)
            .replacingOccurrences(of: "차", with: "\\ucc28").replacingOccurrences(of: "트", with: "\\ud2b8")
        XCTAssertNotNil(ConversationWidget.of(HarnessActivity(id: "escaped", kind: "show_widget", title: "show_widget",
                                                              input: input, output: escaped)),
                        "An answer a harness passes on escaped is still Yardlet's")
        let activity = HarnessActivity(id: "call-rendered", kind: "mcp__yardlet__show_widget", title: "show_widget",
                                       input: input, output: answer.text,
                                       images: [TranscriptImageAttachment(url: picture, name: nil)])
        guard case let .tool(tool) = ConversationActivityProjection.kind(activity, harness: .claudeCode, phase: .completed,
                                                                          isApproved: false) else {
            return XCTFail("A show_widget call is a tool line")
        }
        XCTAssertEqual(tool.widget, ConversationWidget(title: "Diagram", code: html), answer.text)
        XCTAssertTrue(tool.images.isEmpty, "The line draws the view, not the model's picture of it")
        XCTAssertNil(ConversationWidget.of(HarnessActivity(id: "fallback", kind: "show_widget", title: "show_widget",
                                                           input: input, output: "Widget rendered.")))
        XCTAssertNotNil(ConversationWidget.of(HarnessActivity(
            id: "fallback", kind: "show_widget", title: "show_widget", input: input,
            output: WidgetToolCatalog.result(rendered: nil).text)))
    }
}
