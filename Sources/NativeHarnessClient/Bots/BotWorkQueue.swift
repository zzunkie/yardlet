import Foundation

struct BotWork: Equatable, Sendable, Identifiable {
    enum Kind: String, Equatable, Sendable {
        case person
        case promise
        case completedWork
        case draftOutcome
        case missedPromises
        case event
        case schedule
        case call

        var mayStayQuiet: Bool { self != .person && self != .call }
    }

    var id = UUID().uuidString
    var kind: Kind
    var text: String
    var senderID: String?
    var senderName: String?
    var readsExternalContent = false
    var promiseFiringID: String?
    var receivedAt: Date?
    var bundledFiringIDs: [String] = []
    var scheduleRunID: String?
    var chainID: String?
    var callID: String?
    var mayStayQuiet = false

    var firingIDs: [String] { (promiseFiringID.map { [$0] } ?? []) + bundledFiringIDs }

    static func person(_ text: String) -> BotWork { BotWork(kind: .person, text: text) }

    static func promise(_ promise: BotPromise) -> BotWork {
        BotWork(kind: .promise, text: promise.task.isEmpty ? promise.title : promise.task, senderID: promise.botID,
                senderName: promise.title)
    }

    static func promise(_ promise: BotPromise, firing: BotPromiseFiring) -> BotWork {
        var work = Self.promise(promise)
        work.id = "promise-firing-" + firing.id
        work.promiseFiringID = firing.id
        return work
    }

    static func missedPromises(_ missed: [(promise: BotPromise, firing: BotPromiseFiring)], botID: String,
                               timeZone: TimeZone = .current) -> BotWork {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = timeZone
        formatter.formatOptions = [.withFullDate, .withTime, .withColonSeparatorInTime, .withDashSeparatorInDate]
        let lines = missed.map { entry in
            "- \(entry.promise.title) (due \(formatter.string(from: entry.firing.slot))): "
                + (entry.promise.task.isEmpty ? entry.promise.title : entry.promise.task)
        }
        let text = "Yardlet was closed or asleep when these promises came due:\n" + lines.joined(separator: "\n")
            + "\n\nTell the person once, in one message, what was missed and ask whether each is still needed. "
            + "Do any that is still clearly useful now."
        var work = BotWork(kind: .missedPromises, text: text, senderID: botID, senderName: "Yardlet")
        work.id = "missed-promises-" + missed.map(\.firing.id).sorted().joined(separator: "-")
        work.bundledFiringIDs = missed.map(\.firing.id)
        return work
    }

    static func event(_ text: String, botID: String, name: String, id: String) -> BotWork {
        BotWork(id: "event-" + id, kind: .event, text: text, senderID: botID, senderName: name, readsExternalContent: true)
    }

    static func schedule(_ text: String, botID: String, name: String, runID: String) -> BotWork {
        var work = BotWork(id: "schedule-run-" + runID, kind: .schedule, text: text, senderID: botID, senderName: name)
        work.scheduleRunID = runID
        return work
    }

    static func completedWork(_ report: String, fromTask taskID: String, named name: String?) -> BotWork {
        BotWork(kind: .completedWork, text: report, senderID: taskID, senderName: name)
    }

    static func call(_ text: String, from sender: BotParty, callID: String, chainID: String) -> BotWork {
        var work = BotWork(id: "call-" + callID, kind: .call, text: text, senderID: sender.id, senderName: sender.name)
        work.callID = callID
        work.chainID = chainID
        return work
    }

    static func draftOutcome(_ draft: BotDraft) -> BotWork {
        BotWork(id: "draft-outcome-\(draft.id)-\(draft.status.rawValue)-\(draft.sendID)", kind: .draftOutcome,
                text: BotDraftOutcomeText.text(draft), senderID: draft.botID, senderName: "Yardlet",
                readsExternalContent: draft.tainted)
    }

    func handedOn(from context: BotTurnContext?) -> BotWork {
        var work = self
        work.readsExternalContent = work.readsExternalContent || (context?.readExternalContent ?? true)
        return work
    }

    var message: String {
        switch kind {
        case .person:
            return text
        case .promise, .draftOutcome, .missedPromises, .event, .schedule:
            return TaskMessage(senderID: senderID ?? "", senderName: senderName, body: text, relation: .itself).text(in: .yardlet)
        case .completedWork, .call:
            return TaskMessage(senderID: senderID ?? "", senderName: senderName, body: text, relation: .task).text(in: .yardlet)
        }
    }
}

struct BotWorkQueue: Equatable, Sendable {
    private(set) var items: [BotWork] = []

    var isEmpty: Bool { items.isEmpty }
    var count: Int { items.count }

    mutating func enqueue(_ work: BotWork) {
        guard !items.contains(where: { $0.id == work.id }) else { return }
        items.append(work)
    }

    mutating func next() -> BotWork? {
        guard let index = items.firstIndex(where: { $0.kind == .person }) ?? items.indices.first else { return nil }
        return items.remove(at: index)
    }

    mutating func putBack(_ work: BotWork) {
        guard !items.contains(where: { $0.id == work.id }) else { return }
        items.insert(work, at: 0)
    }
}
