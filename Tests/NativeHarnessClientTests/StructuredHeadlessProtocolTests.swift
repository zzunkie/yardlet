import Foundation
import XCTest
@testable import NativeHarnessClient

final class StructuredHeadlessProtocolTests: XCTestCase {
    func testCursorProjectsSessionTextToolAndResult() throws {
        let projector = StructuredHeadlessEventProjector(flavor: .cursor)
        let initEvent: JSONValue = .object([
            "type": .string("system"),
            "subtype": .string("init"),
            "session_id": .string("cursor-session")
        ])
        XCTAssertEqual(
            projector.project(initEvent, hasAssistantText: false).providerSessionID,
            "cursor-session"
        )

        let assistant: JSONValue = .object([
            "type": .string("assistant"),
            "message": .object([
                "content": .array([.object([
                    "type": .string("text"),
                    "text": .string("hello")
                ])])
            ])
        ])
        XCTAssertEqual(
            projector.project(assistant, hasAssistantText: false).payloads,
            [.assistantDelta("hello")]
        )

        let result: JSONValue = .object([
            "type": .string("result"),
            "subtype": .string("success"),
            "result": .string("hello"),
            "session_id": .string("cursor-session")
        ])
        let projection = projector.project(result, hasAssistantText: true)
        XCTAssertTrue(projection.isTerminal)
        XCTAssertEqual(projection.payloads, [.turnCompleted])
    }

    func testCursorErrorResultEndsTheTurnWithoutCompletingIt() throws {
        let projector = StructuredHeadlessEventProjector(flavor: .cursor)
        let projection = projector.project(
            .object([
                "type": .string("result"),
                "subtype": .string("error"),
                "is_error": .bool(true),
                "result": .string("Cursor failed"),
                "session_id": .string("cursor-session")
            ]),
            hasAssistantText: false
        )
        XCTAssertTrue(projection.isTerminal)
        XCTAssertEqual(projection.payloads, [.error(message: "Cursor failed", recoverable: true)])
    }

    func testCursorToolCallStartsAnActivityInProgress() throws {
        let projector = StructuredHeadlessEventProjector(flavor: .cursor)
        let started = projector.project(
            .object([
                "type": .string("tool_call"),
                "call_id": .string("cursor-call"),
                "subtype": .string("started"),
                "tool_call": .object(["ShellToolCall": .object(["command": .string("pwd")])])
            ]),
            hasAssistantText: false
        )
        guard case let .activityStarted(activity) = started.payloads.first else {
            return XCTFail("Cursor must still start in-progress tool cards, got \(started.payloads)")
        }
        XCTAssertEqual(activity.id, "cursor-call")
        XCTAssertEqual(activity.kind, "ShellToolCall")
        XCTAssertTrue(activity.detail?.contains("pwd") == true)
    }

    func testCursorFailedToolCallProjectsFailedOutcome() throws {
        let projector = StructuredHeadlessEventProjector(flavor: .cursor)
        let failures: [(String, JSONValue)] = [
            ("shell failure", .object([
                "type": .string("tool_call"),
                "subtype": .string("completed"),
                "call_id": .string("call-shell-fail"),
                "tool_call": .object([
                    "shellToolCall": .object([
                        "args": .object(["command": .string("exit 1")]),
                        "result": .object([
                            "failure": .object([
                                "exitCode": .integer(1),
                                "stderr": .string("boom")
                            ])
                        ])
                    ])
                ])
            ])),
            ("read error", .object([
                "type": .string("tool_call"),
                "subtype": .string("completed"),
                "call_id": .string("call-read-err"),
                "tool_call": .object([
                    "readToolCall": .object([
                        "args": .object(["path": .string("missing.txt")]),
                        "result": .object([
                            "error": .object(["errorMessage": .string("ENOENT")])
                        ])
                    ])
                ])
            ])),
            ("edit rejected", .object([
                "type": .string("tool_call"),
                "subtype": .string("completed"),
                "call_id": .string("call-edit-rej"),
                "tool_call": .object([
                    "editToolCall": .object([
                        "args": .object(["path": .string("a.swift")]),
                        "result": .object([
                            "rejected": .object(["reason": .string("denied")])
                        ])
                    ])
                ])
            ])),
            ("read fileNotFound", .object([
                "type": .string("tool_call"),
                "subtype": .string("completed"),
                "call_id": .string("call-not-found"),
                "tool_call": .object([
                    "readToolCall": .object([
                        "args": .object(["path": .string("missing.txt")]),
                        "result": .object([
                            "fileNotFound": .object(["path": .string("missing.txt")])
                        ])
                    ])
                ])
            ])),
            ("top-level is_error", .object([
                "type": .string("tool_call"),
                "subtype": .string("completed"),
                "is_error": .bool(true),
                "call_id": .string("call-is-error"),
                "tool_call": .object([
                    "shellToolCall": .object([
                        "args": .object(["command": .string("false")])
                    ])
                ])
            ])),
            ("failed subtype", .object([
                "type": .string("tool_call"),
                "subtype": .string("failed"),
                "call_id": .string("call-subtype-failed"),
                "tool_call": .object([
                    "shellToolCall": .object([
                        "args": .object(["command": .string("false")])
                    ])
                ])
            ])),
            ("uppercase FAILED subtype", .object([
                "type": .string("tool_call"),
                "subtype": .string("FAILED"),
                "call_id": .string("call-subtype-upper"),
                "tool_call": .object([
                    "shellToolCall": .object([
                        "args": .object(["command": .string("false")])
                    ])
                ])
            ])),
            ("nested success non-zero exitCode", .object([
                "type": .string("tool_call"),
                "subtype": .string("completed"),
                "call_id": .string("call-success-exit-1"),
                "tool_call": .object([
                    "shellToolCall": .object([
                        "args": .object(["command": .string("exit 1")]),
                        "result": .object([
                            "success": .object(["exitCode": .integer(1), "stderr": .string("boom")])
                        ])
                    ])
                ])
            ])),
            ("nested success isError true", .object([
                "type": .string("tool_call"),
                "subtype": .string("completed"),
                "call_id": .string("call-success-is-error"),
                "tool_call": .object([
                    "mcpToolCall": .object([
                        "args": .object(["tool": .string("query")]),
                        "result": .object([
                            "success": .object(["isError": .bool(true), "content": .string("denied")])
                        ])
                    ])
                ])
            ])),
            ("boolean success false", .object([
                "type": .string("tool_call"),
                "subtype": .string("completed"),
                "call_id": .string("call-success-false"),
                "tool_call": .object([
                    "shellToolCall": .object([
                        "result": .object(["success": .bool(false)])
                    ])
                ])
            ])),
            ("boolean success false with error", .object([
                "type": .string("tool_call"),
                "subtype": .string("completed"),
                "call_id": .string("call-success-false-err"),
                "tool_call": .object([
                    "editToolCall": .object([
                        "result": .object([
                            "success": .bool(false),
                            "error": .string("Permission denied")
                        ])
                    ])
                ])
            ])),
            ("null success with error object", .object([
                "type": .string("tool_call"),
                "subtype": .string("completed"),
                "call_id": .string("call-success-null-err"),
                "tool_call": .object([
                    "readToolCall": .object([
                        "result": .object([
                            "success": .null,
                            "error": .object(["errorMessage": .string("ENOENT")])
                        ])
                    ])
                ])
            ])),
            ("null success with failure object", .object([
                "type": .string("tool_call"),
                "subtype": .string("completed"),
                "call_id": .string("call-success-null-failure"),
                "tool_call": .object([
                    "shellToolCall": .object([
                        "result": .object([
                            "success": .null,
                            "failure": .object(["exitCode": .integer(1)])
                        ])
                    ])
                ])
            ])),
            ("nested success error string", .object([
                "type": .string("tool_call"),
                "subtype": .string("completed"),
                "call_id": .string("call-success-nested-err"),
                "tool_call": .object([
                    "mcpToolCall": .object([
                        "result": .object([
                            "success": .object(["error": .string("something")])
                        ])
                    ])
                ])
            ])),
            ("boolean success true with sibling error", .object([
                "type": .string("tool_call"),
                "subtype": .string("completed"),
                "call_id": .string("call-success-true-err"),
                "tool_call": .object([
                    "mcpToolCall": .object([
                        "result": .object([
                            "success": .bool(true),
                            "error": .string("something")
                        ])
                    ])
                ])
            ]))
        ]

        var builder = TranscriptBuilder()
        for (name, event) in failures {
            let projection = projector.project(event, hasAssistantText: false)
            guard case let .activityCompleted(activity) = projection.payloads.first else {
                return XCTFail("Expected failed completion for \(name), got \(projection.payloads)")
            }
            XCTAssertEqual(activity.outcome, .failed, name)
            builder.apply(.activityCompleted(activity))
            XCTAssertEqual(builder.entries.last?.content, .activity(activity, state: .failed), name)
        }

        let successes: [(String, JSONValue)] = [
            ("shell success", .object([
                "type": .string("tool_call"),
                "subtype": .string("completed"),
                "call_id": .string("call-shell-ok"),
                "tool_call": .object([
                    "shellToolCall": .object([
                        "args": .object(["command": .string("echo ok")]),
                        "result": .object([
                            "success": .object(["exitCode": .integer(0), "stdout": .string("ok")])
                        ])
                    ])
                ])
            ])),
            ("empty and false error fields", .object([
                "type": .string("tool_call"),
                "subtype": .string("completed"),
                "call_id": .string("call-non-error-fields"),
                "tool_call": .object([
                    "readToolCall": .object([
                        "error": .bool(false),
                        "isError": .bool(false),
                        "args": .object(["path": .string("error.log")]),
                        "result": .object([
                            "error": .string(""),
                            "failure": .null,
                            "rejected": .array([]),
                            "exitCode": .integer(0)
                        ])
                    ])
                ])
            ])),
            ("numeric failed count zero", .object([
                "type": .string("tool_call"),
                "subtype": .string("completed"),
                "call_id": .string("call-failed-zero"),
                "tool_call": .object([
                    "testToolCall": .object([
                        "result": .object([
                            "passed": .integer(10),
                            "failed": .integer(0)
                        ])
                    ])
                ])
            ])),
            ("success with sibling timeout metadata and error words in stdout", .object([
                "type": .string("tool_call"),
                "subtype": .string("completed"),
                "call_id": .string("call-success-timeout-meta"),
                "tool_call": .object([
                    "shellToolCall": .object([
                        "args": .object(["command": .string("grep error failed log.txt")]),
                        "result": .object([
                            "success": .object([
                                "exitCode": .integer(0),
                                "stdout": .string("error: failed match")
                            ]),
                            "timeout": .integer(30_000)
                        ])
                    ])
                ])
            ])),
            ("nested success empty error string", .object([
                "type": .string("tool_call"),
                "subtype": .string("completed"),
                "call_id": .string("call-success-empty-err"),
                "tool_call": .object([
                    "mcpToolCall": .object([
                        "result": .object([
                            "success": .object(["error": .string("")])
                        ])
                    ])
                ])
            ])),
            ("nested success false error", .object([
                "type": .string("tool_call"),
                "subtype": .string("completed"),
                "call_id": .string("call-success-false-error-flag"),
                "tool_call": .object([
                    "mcpToolCall": .object([
                        "result": .object([
                            "success": .object(["error": .bool(false)])
                        ])
                    ])
                ])
            ])),
            ("empty success object", .object([
                "type": .string("tool_call"),
                "subtype": .string("completed"),
                "call_id": .string("call-success-empty-obj"),
                "tool_call": .object([
                    "editToolCall": .object([
                        "result": .object(["success": .object([:])])
                    ])
                ])
            ])),
            ("boolean success true with sibling timeout metadata", .object([
                "type": .string("tool_call"),
                "subtype": .string("completed"),
                "call_id": .string("call-success-true-timeout"),
                "tool_call": .object([
                    "shellToolCall": .object([
                        "result": .object([
                            "success": .bool(true),
                            "timeout": .integer(30_000)
                        ])
                    ])
                ])
            ]))
        ]
        for (name, event) in successes {
            let projected = projector.project(event, hasAssistantText: false)
            guard case let .activityCompleted(okActivity) = projected.payloads.first else {
                return XCTFail("Expected completed tool call for \(name)")
            }
            XCTAssertNil(okActivity.outcome, name)
            builder.apply(.activityCompleted(okActivity))
            XCTAssertEqual(builder.entries.last?.content, .activity(okActivity, state: .completed), name)
        }
    }

    func testCursorProjectsThinkingEventsBlocksAndResultUsage() throws {
        let projector = StructuredHeadlessEventProjector(flavor: .cursor)

        let delta = projector.project(
            .object([
                "type": .string("thinking"),
                "subtype": .string("delta"),
                "text": .string("Inspecting diff"),
                "session_id": .string("cursor-session")
            ]),
            hasAssistantText: false
        )
        XCTAssertEqual(delta.payloads, [.reasoningDelta("Inspecting diff")])

        let completedWithText = projector.project(
            .object([
                "type": .string("thinking"),
                "subtype": .string("completed"),
                "text": .string("Inspecting diff carefully"),
                "session_id": .string("cursor-session")
            ]),
            hasAssistantText: false
        )
        XCTAssertEqual(completedWithText.payloads, [.reasoningCompleted("Inspecting diff carefully")])

        let completedEmpty = projector.project(
            .object([
                "type": .string("thinking"),
                "subtype": .string("completed"),
                "session_id": .string("cursor-session")
            ]),
            hasAssistantText: false
        )
        XCTAssertEqual(completedEmpty.payloads, [])

        let mixedAssistant = projector.project(
            .object([
                "type": .string("assistant"),
                "message": .object([
                    "content": .array([
                        .object(["type": .string("thinking"), "thinking": .string("Step 1")]),
                        .object(["type": .string("text"), "text": .string("Done")])
                    ])
                ])
            ]),
            hasAssistantText: false
        )
        XCTAssertEqual(mixedAssistant.payloads, [.reasoningDelta("Step 1"), .assistantDelta("Done")])

        let camelResult = projector.project(
            .object([
                "type": .string("result"),
                "subtype": .string("success"),
                "result": .string("Done"),
                "total_cost_usd": .number(0.015),
                "usage": .object([
                    "inputTokens": .integer(400),
                    "cacheReadTokens": .integer(120),
                    "outputTokens": .integer(80),
                    "reasoningTokens": .integer(25)
                ]),
                "session_id": .string("cursor-session")
            ]),
            hasAssistantText: true
        )
        XCTAssertTrue(camelResult.isTerminal)
        XCTAssertEqual(
            camelResult.payloads,
            [
                .usageUpdated(HarnessProtocolUsage(
                    inputTokens: 400,
                    cachedInputTokens: 120,
                    outputTokens: 80,
                    reasoningTokens: 25,
                    totalCostUSD: 0.015,
                    contextWindowTokens: nil,
                    contextUsedTokens: nil,
                    extensionValues: [:]
                )),
                .turnCompleted
            ]
        )

        let snakeResult = projector.project(
            .object([
                "type": .string("result"),
                "subtype": .string("success"),
                "result": .string("Done"),
                "usage": .object([
                    "input_tokens": .integer(200),
                    "cache_read_input_tokens": .integer(50),
                    "output_tokens": .integer(40)
                ])
            ]),
            hasAssistantText: true
        )
        XCTAssertEqual(
            snakeResult.payloads,
            [
                .usageUpdated(HarnessProtocolUsage(
                    inputTokens: 200,
                    cachedInputTokens: 50,
                    outputTokens: 40,
                    reasoningTokens: nil,
                    totalCostUSD: nil,
                    contextWindowTokens: nil,
                    contextUsedTokens: nil,
                    extensionValues: [:]
                )),
                .turnCompleted
            ]
        )
    }
}
