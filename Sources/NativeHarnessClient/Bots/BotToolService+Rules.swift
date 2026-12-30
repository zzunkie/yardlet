import Foundation
import YardletAgentTools

extension BotToolService {
    func changeRules(_ arguments: ToolJSON, botID: String) async throws -> AgentToolResult {
        guard turns.current(botID: botID)?.provenance == .person else {
            return .failure("Only the person's own message can change your rules; tell them what you would change.",
                            .refused, retry: .no)
        }
        guard let revision = try store.activeRevision(botID: botID),
              case let .success(active) = BotDefinitionDocument.parse(revision.snapshot.definitionText) else {
            return .failure("Yardlet could not read your current rules.", .unreachable, retry: .later)
        }
        let edits: BotRuleEdits
        switch Self.ruleEdits(arguments, earlier: active.definition.schedules) {
        case let .failure(problem): return .failure(problem.text, .invalidArguments, retry: .withChanges)
        case let .success(read): edits = read
        }
        guard let proposal = BotRuleProposal.make(botID: botID, active: active, instructions: revision.snapshot.instructions,
                                                  edits: edits) else {
            return .text("Nothing would change; your rules already say that.")
        }
        guard await rulesProposed(proposal) else {
            return .failure("Yardlet could not show the change to the person.", .unreachable, retry: .later)
        }
        return .text("Shown to the person as a card. Nothing changes until they confirm; the answer comes back "
            + "as a later message.")
    }

    private static func ruleEdits(_ arguments: ToolJSON, earlier: [BotTrigger]) -> Result<BotRuleEdits, DraftProblem> {
        var edits = BotRuleEdits()
        if let job = arguments[Key.job]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) {
            guard !job.isEmpty else { return .failure(DraftProblem(text: "job is empty.")) }
            edits.job = job
        }
        if let items = arguments[Key.schedules]?.arrayValue {
            var schedules: [BotTrigger] = []
            for item in items {
                guard let when = item[Key.when]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !when.isEmpty
                else { return .failure(DraftProblem(text: "Every schedule needs when.")) }
                schedules.append(.proposed(name: item[Key.name]?.stringValue, when: when, task: item[Key.task]?.stringValue,
                                           replacing: earlier))
            }
            edits.schedules = schedules
        }
        if let entries = arguments[Key.see]?.arrayValue {
            guard let access = BotRuleEdits.access(from: entries.compactMap(\.stringValue)) else {
                return .failure(DraftProblem(text: "see takes calendar, mail, web, projects, mail:<name> or "
                    + "calendar:<name>."))
            }
            edits.access = access
        }
        if let value = arguments[Key.speaksFirst]?.stringValue {
            guard let speaks = BotSpeaksFirst(rawValue: value) else {
                return .failure(DraftProblem(text: "speaks_first is never or when_needed."))
            }
            edits.speaksFirst = speaks
        }
        guard !edits.isEmpty else { return .failure(DraftProblem(text: "Give at least one of job, schedules, see or "
            + "speaks_first.")) }
        return .success(edits)
    }
}
