import Foundation

extension BotRuntime {
    func perform(_ work: BotWork) async -> BotTurnReport? {
        let firings = work.firingIDs.filter(isOpenFiring)
        if !work.firingIDs.isEmpty, firings.isEmpty { return nil }
        if let runID = work.scheduleRunID {
            guard let run = try? store.scheduleRun(runID), run.deliveredAt == nil, !run.abandoned else { return nil }
        }
        if work.kind == .person { try? store.resetExchanges("bot:" + botID) }
        if let answered = await answerSpokenApproval(work) { return answered }
        let source = await log.nextPosition() ?? BotSourceRef(taskID: botID, position: nil)
        turns.begin(work, botID: botID, source: source)
        var report = await run(work)
        let context = turns.end(botID: botID)
        report.notices = context?.notices ?? []
        report.quiet = report.result.succeeded && BotProactive.isQuiet(report.result.reply, for: work)
        if !queue.items.contains(where: { $0.id == work.id }) {
            settle(work, report, firings: firings, source: source,
                   tainted: context?.readExternalContent ?? work.readsExternalContent)
        }
        return report
    }

    func noteExternalContent() {
        turns.noteExternalContent(botID: botID)
    }

    private func isOpenFiring(_ id: String) -> Bool {
        guard let firing = try? store.promiseFiring(id), firing.deliveredAt == nil, !firing.abandoned else { return false }
        return (try? store.promise(firing.promiseID))?.status == .open
    }

    private func settle(_ work: BotWork, _ report: BotTurnReport, firings: [String], source: BotSourceRef, tainted: Bool) {
        let succeeded = report.result.succeeded
        let outcome: String = switch report.result.outcome {
        case .completed: report.quiet ? "checked, nothing to do" : "delivered"
        case let .failed(reason): reason
        case .cancelled: "cancelled"
        }
        for id in firings {
            guard let firing = try? store.settlePromiseFiring(id, succeeded: succeeded, outcome: outcome, source: source),
                  let promise = try? store.promise(firing.promiseID) else { continue }
            if promise.status == .paused, !succeeded, BotPromiseSchedule.firstAskAboutPause(promise, store: store) {
                notify?(.promisePaused(promise, .repeatedFailures))
            }
            if succeeded, !report.quiet, promise.trigger?.isRecurring == true {
                try? store.recordDigest(botID: botID, source: "promise:" + promise.id, title: promise.title)
            }
        }
        if let runID = work.scheduleRunID, let run = try? store.scheduleRun(runID),
           let state = try? store.settleScheduleRun(runID, succeeded: succeeded) {
            let name = work.senderName ?? run.key
            if succeeded, !report.quiet {
                try? store.recordDigest(botID: botID, source: "schedule:" + run.key, title: name)
            }
            if state.paused, !succeeded,
               (try? store.recordActivityOnce(botID: botID, kind: BotActivityKind.promisePaused, summary: name,
                                              targetRef: run.key, idempotencyKey: "schedule-paused-\(run.key)-\(run.id)")) != nil {
                notify?(.schedulePaused(botID: botID, key: run.key, name: name))
            }
        }
        if report.quiet {
            _ = try? store.recordActivityOnce(botID: botID, kind: BotActivityKind.checkedNothing,
                                              summary: BotProactive.checkedNothing, targetRef: work.id,
                                              idempotencyKey: "checked-" + work.id)
        }
        guard report.sent != nil else { return }
        let mark = BotTurnMark(botID: botID, taskID: source.taskID, position: report.quiet ? nil : source.position,
                               kind: work.kind, tainted: tainted, at: now())
        try? store.recordTurn(mark, usage: report.result.usage, category: BotUsageCategory.of(work.kind))
    }
}
