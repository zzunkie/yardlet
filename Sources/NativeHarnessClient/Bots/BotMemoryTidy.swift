import Foundation

struct BotMemoryTidyContext: Sendable {
    var target: BotTarget
    var emptyRoot: URL
    var log: any BotConversationLog
}

struct BotMemoryTidy: Sendable {
    let botID: String
    let store: BotStateStore
    let runner: any BotRunner
    var calendar = Calendar.autoupdatingCurrent

    func dueAt() throws -> Date? {
        let after = try store.lastTidyThrough(botID: botID)
        guard let last = try store.turnMarks(botID: botID, after: after).last(where: { $0.kind == .person }) else {
            return nil
        }
        return last.at.addingTimeInterval(BotLimits.quietHoursBeforeCleanup)
    }

    func canRun(on target: BotTarget) -> Bool {
        runner.profile(for: target.harnessID)?.capabilities.closesEveryWayOut == true
    }

    func run(_ context: BotMemoryTidyContext) async throws -> BotMemoryTidyRun? {
        let now = store.now()
        guard let due = try dueAt(), due <= now, canRun(on: context.target) else { return nil }
        let after = try store.lastTidyThrough(botID: botID)
        let marks = try store.turnMarks(botID: botID, after: after, through: now)
        guard let through = marks.last?.at else { return nil }
        let input = BotTidyInput.build(marks: marks, items: try await context.log.items(),
                                       memories: try store.memories(forBot: botID))
        let folder = context.emptyRoot.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let launch = BotRunnerLaunch(botID: botID, workingFolder: folder, harnessID: context.target.harnessID,
                                     accountID: context.target.accountID, instructions: nil, policy: .toolFree)
        let result: BotTurnResult
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let session = try await runner.start(launch)
            result = await runner.send(input.prompt, in: session)
            await runner.stop(session)
        } catch {
            return try settleFailure("\(error)", after: after, through: through)
        }
        try store.recordUsage(botID: botID, category: .tidy, usage: result.usage)
        guard result.succeeded else { return try settleFailure("the tidy turn did not finish", after: after, through: through) }
        guard let edits = BotTidyEdit.parse(result.reply) else {
            return try settleFailure("the tidy answer was not a list of edits", after: after, through: through,
                                     giveUp: true)
        }
        var run = BotMemoryTidyRun(id: UUID().uuidString, botID: botID, ranAt: now, through: through)
        try apply(edits, input: input, to: &run)
        try store.recordTidy(run)
        return run
    }

    func undo(_ runID: String) throws -> BotMemoryTidyRun? {
        guard let run = try store.tidyRun(runID), run.botID == botID else { return nil }
        return try store.undoTidy(runID)
    }

    private func settleFailure(_ reason: String, after: Date?, through: Date,
                               giveUp: Bool = false) throws -> BotMemoryTidyRun {
        let failures = try store.tidyFailuresInARow(botID: botID) + 1
        let advance = giveUp || failures >= BotLimits.failuresBeforePause
        let run = BotMemoryTidyRun(id: UUID().uuidString, botID: botID, ranAt: store.now(),
                                   through: advance ? through : (after ?? .distantPast), failure: reason)
        try store.recordTidy(run)
        return run
    }

    func apply(_ edits: [BotTidyEdit], input: BotTidyInput, to run: inout BotMemoryTidyRun) throws {
        let editor = BotMemoryEditor(store: store, botID: botID)
        let refusals = try store.tidyRefusals(botID: botID)
        let dayStart = calendar.startOfDay(for: run.ranAt)
        var room = BotLimits.cleanupNewLinesPerDay - (try store.linesAddedByTidy(botID: botID, since: dayStart))
        let ordered = edits.filter { $0.op == "remove" } + edits.filter { $0.op == "update" } + edits.filter { $0.op == "add" }
        for edit in ordered {
            let provenance = provenance(of: edit, in: input)
            let source = input.turn(edit.turn).map { BotSourceRef(taskID: $0.mark.taskID, position: $0.mark.position) }
            let write: BotMemoryWrite
            switch edit.op {
            case "add":
                guard room > 0, let text = edit.text, let scope = edit.scope.flatMap(BotMemoryScope.init(rawValue:)),
                      scope == .currentState || provenance != .botInference,
                      !refusals.contains(BotMemoryText.normalizedKey(text)) else {
                    run.refused += 1
                    continue
                }
                write = try editor.add(text, scope: scope, provenance: provenance, source: source, batchID: run.id)
                if case .saved = write { room -= 1 }
            case "update":
                guard let id = edit.id, let text = edit.text, provenance != .external, try unchanged(id, since: input) else {
                    run.refused += 1
                    continue
                }
                write = try editor.update(id, to: text, provenance: provenance, batchID: run.id)
            case "remove":
                guard let id = edit.id, provenance != .external, try unchanged(id, since: input) else {
                    run.refused += 1
                    continue
                }
                write = try editor.forget(id, provenance: provenance, batchID: run.id)
            default:
                run.refused += 1
                continue
            }
            switch (write, edit.op) {
            case (.saved, "add"): run.added += 1
            case (.saved, "update"): run.updated += 1
            case (.saved, "remove"): run.removed += 1
            case (.unchanged, _): break
            default: run.refused += 1
            }
        }
    }

    private func provenance(of edit: BotTidyEdit, in input: BotTidyInput) -> BotMemoryProvenance {
        guard !input.anyTainted else { return .external }
        return input.turn(edit.turn)?.mark.kind == .person ? .person : .botInference
    }

    private func unchanged(_ id: String, since input: BotTidyInput) throws -> Bool {
        guard let read = input.memories.first(where: { $0.id == id }), let now = try store.memory(id) else { return false }
        return now.revision == read.revision && now.status == read.status
    }
}
