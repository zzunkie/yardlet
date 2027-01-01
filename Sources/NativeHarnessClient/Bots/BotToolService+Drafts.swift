import Foundation
import YardletAgentTools

extension BotToolService {
    func draft(_ arguments: ToolJSON, botID: String) async throws -> AgentToolResult {
        guard let gate = await draftGate(botID) else {
            return .failure("This bot cannot send anything yet.", .refused, retry: .no)
        }
        do {
            switch BotToolCatalog.DraftAction(rawValue: arguments[Key.action]?.stringValue ?? "") {
            case .list:
                return .text(BotToolText.draftList(try await gate.open()))
            case .propose:
                return .text(BotDraftOutcomeText.proposed(try await gate.propose(try content(arguments))))
            case .revise:
                let id = arguments[Key.id]?.stringValue ?? ""
                guard !id.isEmpty else { return Self.draftMissing(Key.id) }
                return .text(BotDraftOutcomeText.proposed(try await gate.revise(id, to: try content(arguments))))
            case nil:
                return Self.draftMissing(Key.action)
            }
        } catch let refusal as BotDraftRefusal {
            return .failure(BotToolText.draftRefusal(refusal), .refused, retry: .withChanges)
        } catch let problem as DraftProblem {
            return .failure(problem.text, .invalidArguments, retry: .withChanges)
        } catch let error as BotStateStoreError {
            if case .notFound = error {
                return .failure(BotToolText.draftRefusal(.notFound(arguments[Key.id]?.stringValue ?? "")), .notFound,
                                retry: .withChanges)
            }
            throw error
        }
    }

    private func content(_ arguments: ToolJSON) throws -> BotDraftContent {
        let kind = try BotOutgoingRules.kind(named: arguments[Key.kind]?.stringValue ?? "")
        let account = (arguments[Key.account]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !account.isEmpty else { throw DraftProblem(text: "\(Key.account) is missing.") }
        var details: [String: String] = [:]
        if kind == .invite {
            let calendar = calendar()
            guard let start = moment(arguments[Key.start], calendar: calendar),
                  let end = moment(arguments[Key.end], calendar: calendar) else {
                throw DraftProblem(text: "An invite needs start and end as ISO 8601 times, such as "
                    + "\"2026-10-18T09:00:00+09:00\".")
            }
            guard end > start else { throw DraftProblem(text: "end must be after start.") }
            details[BotDraftDetail.start] = ScheduleToolText.iso(start, calendar: calendar)
            details[BotDraftDetail.end] = ScheduleToolText.iso(end, calendar: calendar)
            let location = (arguments[Key.location]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !location.isEmpty { details[BotDraftDetail.location] = location }
        }
        let mailOnly = kind == .mail
        return BotDraftContent(kind: kind, channel: account, recipients: Self.list(arguments[Key.to]),
                               cc: mailOnly ? Self.list(arguments[Key.cc]) : [],
                               bcc: mailOnly ? Self.list(arguments[Key.bcc]) : [],
                               subject: arguments[Key.subject]?.stringValue ?? "",
                               body: arguments[Key.body]?.stringValue ?? "",
                               attachments: mailOnly ? Self.list(arguments[Key.attachments]).map {
                                   BotDraftAttachment(location: WorkspaceFileLocation.namedByAgent($0))
                               } : [],
                               details: details)
    }

    private func moment(_ value: ToolJSON?, calendar: Calendar) -> Date? {
        let text = (value?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : ScheduleToolText.moment(text, calendar: calendar)
    }

    private static func list(_ value: ToolJSON?) -> [String] {
        switch value {
        case let .string(text)?: [text]
        case let .array(items)?: items.compactMap(\.stringValue)
        default: []
        }
    }

    private static func draftMissing(_ key: String) -> AgentToolResult {
        .failure("\(key) is missing.", .invalidArguments, retry: .withChanges)
    }

    struct DraftProblem: Error {
        var text: String
    }
}
