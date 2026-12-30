import Foundation
import YardletAgentTools

protocol BotToolHandling: AnyObject, Sendable {
    func callBotTool(named name: String, arguments: ToolJSON, botID: String) async -> AgentToolResult
    func access(botID: String) -> BotAccess
    func noteExternalContent(botID: String)
}

final class BotToolService: BotToolHandling, @unchecked Sendable {
    typealias Key = BotToolCatalog.Key

    let store: BotStateStore
    let turns: BotTurnContexts
    let now: @Sendable () -> Date
    let calendar: @Sendable () -> Calendar
    let draftGate: @Sendable (String) async -> BotDraftGate?
    let rulesProposed: @Sendable (BotRuleProposal) async -> Bool
    private let promisesChanged: @Sendable () -> Void

    init(store: BotStateStore, turns: BotTurnContexts = .shared, now: @escaping @Sendable () -> Date = Date.init,
         calendar: @escaping @Sendable () -> Calendar = { Calendar.autoupdatingCurrent },
         draftGate: @escaping @Sendable (String) async -> BotDraftGate? = { _ in nil },
         rulesProposed: @escaping @Sendable (BotRuleProposal) async -> Bool = { _ in false },
         promisesChanged: @escaping @Sendable () -> Void = {}) {
        self.rulesProposed = rulesProposed
        self.store = store
        self.turns = turns
        self.now = now
        self.calendar = calendar
        self.draftGate = draftGate
        self.promisesChanged = promisesChanged
    }

    func access(botID: String) -> BotAccess {
        guard let revision = try? store.activeRevision(botID: botID),
              case let .success(document) = BotDefinitionDocument.parse(revision.snapshot.definitionText) else {
            return .nothing
        }
        return BotAccess(document.definition)
    }

    func noteExternalContent(botID: String) {
        turns.noteExternalContent(botID: botID)
    }

    func callBotTool(named name: String, arguments: ToolJSON, botID: String) async -> AgentToolResult {
        do {
            switch name {
            case BotToolCatalog.memory: return try memory(arguments, botID: botID)
            case BotToolCatalog.promise:
                if arguments[Key.action]?.stringValue == BotToolCatalog.PromiseAction.changeRules.rawValue {
                    return try await changeRules(arguments, botID: botID)
                }
                return try promise(arguments, botID: botID)
            case BotToolCatalog.draft: return try await draft(arguments, botID: botID)
            default: return .failure("No bot tool named \(name).", .unknownTool, retry: .withChanges)
            }
        } catch {
            return .failure("Yardlet could not read or write this bot's state: \(error)", .unreachable, retry: .later)
        }
    }

    private func turn(_ botID: String) -> (provenance: BotMemoryProvenance, source: BotSourceRef?) {
        guard let context = turns.current(botID: botID) else { return (.external, nil) }
        return (context.provenance, context.source)
    }

    private func memory(_ arguments: ToolJSON, botID: String) throws -> AgentToolResult {
        let editor = BotMemoryEditor(store: store, botID: botID)
        let (provenance, source) = turn(botID)
        let text = arguments[Key.text]?.stringValue ?? ""
        let id = arguments[Key.id]?.stringValue ?? ""
        switch BotToolCatalog.MemoryAction(rawValue: arguments[Key.action]?.stringValue ?? "") {
        case .list:
            return .text(BotToolText.memoryList(try editor.visible()))
        case .add:
            let scope: BotMemoryScope = arguments[Key.section]?.stringValue == BotToolCatalog.Section.aboutMe.rawValue
                ? .aboutMe : .currentState
            return reply(try editor.add(text, scope: scope, provenance: provenance, source: source,
                                        anyway: arguments[Key.anyway] == .bool(true)), botID: botID)
        case .update:
            guard !id.isEmpty else { return Self.missing(Key.id) }
            return reply(try editor.update(id, to: text, provenance: provenance), botID: botID)
        case .forget:
            guard !id.isEmpty else { return Self.missing(Key.id) }
            return reply(try editor.forget(id, provenance: provenance), botID: botID)
        case nil:
            return Self.missing(Key.action)
        }
    }

    private func reply(_ write: BotMemoryWrite, botID: String) -> AgentToolResult {
        if case let .saved(_, _, notice?) = write { turns.add(notice, botID: botID) }
        let text = BotToolText.memoryReply(write)
        if case .refused = write { return .failure(text, .refused, retry: .withChanges) }
        return .text(text)
    }

    private func promise(_ arguments: ToolJSON, botID: String) throws -> AgentToolResult {
        let action = BotToolCatalog.PromiseAction(rawValue: arguments[Key.action]?.stringValue ?? "")
        if action == .add || action == .cancel, turn(botID).provenance == .external {
            return .failure(BotToolText.outsidePromiseRefusal, .refused, retry: .withChanges)
        }
        switch action {
        case .list:
            return .text(BotToolText.promiseList(try store.promises(botID: botID, statuses: [.open]),
                                                 calendar: calendar()))
        case .add:
            return try addPromise(arguments, botID: botID)
        case .changeRules:
            return .failure("change_rules is not available here.", .refused, retry: .no)
        case .cancel:
            let id = arguments[Key.id]?.stringValue ?? ""
            guard let promise = try store.promise(id), promise.botID == botID, promise.status == .open else {
                return .failure("No open promise has the id \"\(id)\". Call list to see them.", .notFound,
                                retry: .withChanges)
            }
            _ = try store.updatePromise(id) { $0.status = .cancelled }
            try store.recordActivity(botID: botID, kind: BotActivityKind.promiseCancelled, summary: promise.title,
                                     targetRef: id, source: turn(botID).source)
            promisesChanged()
            return .text("Cancelled the promise \"\(promise.title)\".")
        case nil:
            return Self.missing(Key.action)
        }
    }

    private func addPromise(_ arguments: ToolJSON, botID: String) throws -> AgentToolResult {
        let what = (arguments[Key.what]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let at = (arguments[Key.at]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !what.isEmpty else { return Self.missing(Key.what) }
        guard what.count <= BotLimits.promiseTextCharacters else {
            return .failure("what is too long; keep it under \(BotLimits.promiseTextCharacters) characters.",
                            .invalidArguments, retry: .withChanges)
        }
        guard !BotMemorySecrets.holdsSecret(what) else {
            return .failure(BotToolText.secretRefusal, .refused, retry: .withChanges)
        }
        let calendar = calendar()
        let now = now()
        guard let moment = ScheduleToolText.moment(at, calendar: calendar) else {
            return .failure("at \"\(at)\" is not a time. Give an ISO 8601 time such as \"2026-10-18T09:00:00+09:00\".",
                            .invalidArguments, retry: .withChanges)
        }
        guard moment > now, moment.timeIntervalSince(now) <= BotLimits.promiseHorizon else {
            return .failure("at must be after now (\(ScheduleToolText.iso(now, calendar: calendar))) and within a year.",
                            .invalidArguments, retry: .withChanges)
        }
        let source = turn(botID).source
        let title = BotToolText.title(of: what)
        let promise = try store.addPromise(botID: botID, title: title, task: what,
                                           whenSpec: ScheduleToolText.iso(moment, calendar: calendar), source: source,
                                           trigger: .once(moment))
        try store.recordActivity(botID: botID, kind: BotActivityKind.promiseMade, summary: title, targetRef: promise.id,
                                 source: source)
        promisesChanged()
        return .text("Promise saved (id: \(promise.id)). Yardlet will send \"\(title)\" to this conversation at "
            + "\(promise.whenSpec), once.")
    }

    private static func missing(_ key: String) -> AgentToolResult {
        .failure("\(key) is missing.", .invalidArguments, retry: .withChanges)
    }
}
