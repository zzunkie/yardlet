import Foundation

extension BotRuntime {
    func perform(_ work: BotWork) async -> BotTurnReport? {
        if let firingID = work.promiseFiringID {
            guard let firing = try? store.promiseFiring(firingID), firing.deliveredAt == nil, !firing.abandoned,
                  (try? store.promise(firing.promiseID))?.status == .open else {
                return nil
            }
        }
        if let answered = await answerSpokenApproval(work) { return answered }
        let source = await log.nextPosition() ?? BotSourceRef(taskID: botID, position: nil)
        turns.begin(work, botID: botID, source: source)
        var report = await run(work)
        report.notices = turns.end(botID: botID)?.notices ?? []
        if let firingID = work.promiseFiringID, !queue.items.contains(where: { $0.id == work.id }) {
            let outcome: String = switch report.result.outcome {
            case .completed: "delivered"
            case let .failed(reason): reason
            case .cancelled: "cancelled"
            }
            _ = try? store.settlePromiseFiring(firingID, succeeded: report.result.succeeded, outcome: outcome, source: source)
        }
        return report
    }

    func noteExternalContent() {
        turns.noteExternalContent(botID: botID)
    }
}
