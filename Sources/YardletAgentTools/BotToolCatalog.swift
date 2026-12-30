import Foundation

package enum BotToolCatalog {
    package static let memory = "bot_memory"
    package static let promise = "bot_promise"
    package static let draft = "bot_draft"

    package static let names: [String] = [memory, promise, draft]

    package enum Key {
        package static let action = "action"
        package static let id = "id"
        package static let text = "text"
        package static let section = "section"
        package static let anyway = "anyway"
        package static let what = "what"
        package static let at = "at"
        package static let kind = "kind"
        package static let account = "account"
        package static let to = "to"
        package static let cc = "cc"
        package static let bcc = "bcc"
        package static let subject = "subject"
        package static let body = "body"
        package static let attachments = "attachments"
        package static let start = "start"
        package static let end = "end"
        package static let location = "location"
        package static let job = "job"
        package static let schedules = "schedules"
        package static let see = "see"
        package static let speaksFirst = "speaks_first"
        package static let name = "name"
        package static let when = "when"
        package static let task = "task"
    }

    package enum MemoryAction: String, CaseIterable, Sendable {
        case list, add, update, forget
    }

    package enum PromiseAction: String, CaseIterable, Sendable {
        case list, add, cancel
        case changeRules = "change_rules"
    }

    package enum DraftAction: String, CaseIterable, Sendable {
        case propose, revise, list
    }

    package enum DraftKind: String, CaseIterable, Sendable {
        case mail, invite
    }

    package enum Section: String, CaseIterable, Sendable {
        case aboutMe = "about_me"
        case current
    }

    package static func definition(named name: String) -> AgentToolDefinition? {
        tools.first { $0.name == name }
    }

    package static func tools(drafting kinds: [DraftKind], accounts: [String]) -> [ToolJSON] {
        tools.compactMap { tool in
            guard tool.name == draft else { return tool.json }
            guard !kinds.isEmpty, case var .object(fields) = tool.json, case var .object(schema)? = fields["inputSchema"],
                  case var .object(properties)? = schema["properties"] else { return nil }
            properties[Key.kind] = enumProperty(kinds.map(\.rawValue), "mail: a message. invite: a calendar invitation.")
            properties[Key.account] = enumProperty(accounts, "The account it goes out from.")
            schema["properties"] = .object(properties)
            fields["inputSchema"] = .object(schema)
            return .object(fields)
        }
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
                + "cancel drops one by id. change_rules shows the person a change to your own rules when they ask "
                + "for one: your job, your regular schedules or what you can see. Give only what changes, each as "
                + "the whole new value; nothing changes until they confirm.",
            inputSchema: object([
                Key.action: enumProperty(PromiseAction.allCases.map(\.rawValue), "What to do."),
                Key.what: property("string", "For add: what to do or say then, written as a note to yourself."),
                Key.at: property("string", "For add: when, as an ISO 8601 time, with an offset "
                    + "(\"2026-10-18T09:00:00+09:00\") or in the person's local time (\"2026-10-18T09:00\")."),
                Key.id: property("string", "For cancel: a promise id from list or add."),
                Key.job: property("string", "For change_rules: your whole new job, in the person's words."),
                Key.schedules: .object([
                    "type": .string("array"),
                    "items": object([
                        Key.name: property("string", "A short name."),
                        Key.when: property("string", "Such as \"weekdays 11:00\", \"mon, thu 9:00\" or \"every 4 hours\"."),
                        Key.task: property("string", "What to do then.")
                    ], required: [Key.when]),
                    "description": .string("For change_rules: every regular schedule you should have afterwards.")
                ]),
                Key.see: stringList("For change_rules: everything you may see afterwards: calendar, mail, web or "
                    + "projects, or one account as mail:<name> or calendar:<name>."),
                Key.speaksFirst: enumProperty(["never", "when_needed"], "For change_rules: whether you may speak "
                    + "first when something needs the person.")
            ], required: [Key.action]),
            readOnly: false,
            openWorld: false,
            weighedByYardlet: true
        ),
        AgentToolDefinition(
            name: draft,
            title: "Bot draft",
            description: "The only way to send mail or a calendar invitation. propose shows the person a draft and "
                + "returns at once; nothing goes out until they approve it, and the result comes back as a later "
                + "message. revise changes an open draft by id and shows it again. list shows open drafts.",
            inputSchema: object([
                Key.action: enumProperty(DraftAction.allCases.map(\.rawValue), "What to do."),
                Key.id: property("string", "For revise: a draft id from propose or list."),
                Key.kind: enumProperty(DraftKind.allCases.map(\.rawValue), "mail: a message. invite: a calendar invitation."),
                Key.account: property("string", "The account it goes out from."),
                Key.to: stringList("Recipients, or for invite the people invited. One address each."),
                Key.cc: stringList("Cc addresses, for mail."),
                Key.bcc: stringList("Bcc addresses, for mail."),
                Key.subject: property("string", "The subject, or for invite the event's title."),
                Key.body: property("string", "The plain-text body, or for invite the event's description."),
                Key.attachments: stringList("Absolute paths of files to attach, for mail."),
                Key.start: property("string", "For invite: when it starts, as an ISO 8601 time with an offset."),
                Key.end: property("string", "For invite: when it ends, as an ISO 8601 time with an offset."),
                Key.location: property("string", "For invite: where, if anywhere.")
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

    private static func stringList(_ description: String) -> ToolJSON {
        .object(["type": .string("array"), "items": .object(["type": .string("string")]),
                 "description": .string(description)])
    }

    private static func enumProperty(_ values: [String], _ description: String) -> ToolJSON {
        .object(["type": .string("string"), "enum": .array(values.map { .string($0) }),
                 "description": .string(description)])
    }
}
