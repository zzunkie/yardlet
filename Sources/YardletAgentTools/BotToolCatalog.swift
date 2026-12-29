import Foundation

package enum BotToolCatalog {
    package static let memory = "bot_memory"
    package static let promise = "bot_promise"

    package static let names: [String] = [memory, promise]

    package enum Key {
        package static let action = "action"
        package static let id = "id"
        package static let text = "text"
        package static let section = "section"
        package static let anyway = "anyway"
        package static let what = "what"
        package static let at = "at"
    }

    package enum MemoryAction: String, CaseIterable, Sendable {
        case list, add, update, forget
    }

    package enum PromiseAction: String, CaseIterable, Sendable {
        case list, add, cancel
    }

    package enum Section: String, CaseIterable, Sendable {
        case aboutMe = "about_me"
        case current
    }

    package static func definition(named name: String) -> AgentToolDefinition? {
        tools.first { $0.name == name }
    }

    package static let tools: [AgentToolDefinition] = [
        AgentToolDefinition(
            name: memory,
            title: "Bot memory",
            description: "Your memory as this bot, kept by Yardlet. list shows each line with its id. add saves one "
                + "short fact; when similar lines exist it saves nothing and returns them, so you update one of them "
                + "with the merged text or add again with anyway. update rewrites a line by id. forget removes a line "
                + "by id when the person asks; it is not saved again later. Both sections together hold about 3,000 "
                + "tokens; when a write is refused for size, merge or shorten lines first. Passwords, keys and "
                + "verification codes are never saved.",
            inputSchema: object([
                Key.action: enumProperty(MemoryAction.allCases.map(\.rawValue), "What to do."),
                Key.text: property("string", "The line to add, or the new text for update. One fact, in the "
                    + "person's language."),
                Key.section: enumProperty(Section.allCases.map(\.rawValue), "about_me: lasting facts and "
                    + "preferences about the person, shared with their other bots. current: what is going on now, "
                    + "for this bot only. Defaults to current."),
                Key.id: property("string", "A line's id, from list or an earlier result. For update and forget."),
                Key.anyway: property("boolean", "For add: true saves a new fact after you checked the similar "
                    + "lines. For a line the person had you forget, it saves only when the person asks now to keep it.")
            ], required: [Key.action]),
            readOnly: false,
            openWorld: false,
            weighedByYardlet: true
        ),
        AgentToolDefinition(
            name: promise,
            title: "Bot promise",
            description: "Promises Yardlet keeps for you. add registers something you will do or say at a time; "
                + "at that time Yardlet sends it to this conversation once, even after a restart. Never tell the "
                + "person you will do something later without adding it here. list shows open promises with ids; "
                + "cancel drops one by id.",
            inputSchema: object([
                Key.action: enumProperty(PromiseAction.allCases.map(\.rawValue), "What to do."),
                Key.what: property("string", "For add: what to do or say then, written as a note to yourself."),
                Key.at: property("string", "For add: when, as an ISO 8601 time, with an offset "
                    + "(\"2026-10-18T09:00:00+09:00\") or in the person's local time (\"2026-10-18T09:00\")."),
                Key.id: property("string", "For cancel: a promise id from list or add.")
            ], required: [Key.action]),
            readOnly: false,
            openWorld: false,
            weighedByYardlet: true
        )
    ]

    private static func object(_ properties: [String: ToolJSON], required: [String]) -> ToolJSON {
        .object([
            "type": .string("object"),
            "properties": .object(properties),
            "required": .array(required.map { .string($0) }),
            "additionalProperties": .bool(false)
        ])
    }

    private static func property(_ type: String, _ description: String) -> ToolJSON {
        .object(["type": .string(type), "description": .string(description)])
    }

    private static func enumProperty(_ values: [String], _ description: String) -> ToolJSON {
        .object(["type": .string("string"), "enum": .array(values.map { .string($0) }),
                 "description": .string(description)])
    }
}
