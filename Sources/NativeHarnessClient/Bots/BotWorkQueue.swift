import Foundation

struct BotWork: Equatable, Sendable, Identifiable {
    enum Kind: String, Equatable, Sendable {
        case person
        case promise
        case completedWork
        case draftOutcome
    }

    var id = UUID().uuidString
    var kind: Kind
    var text: String
    var senderID: String?
    var senderName: String?
    var readsExternalContent = false
    var promiseFiringID: String?
    var receivedAt: Date?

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

    static func completedWork(_ report: String, fromTask taskID: String, named name: String?) -> BotWork {
        BotWork(kind: .completedWork, text: report, senderID: taskID, senderName: name)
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
        case .promise, .draftOutcome:
            return TaskMessage(senderID: senderID ?? "", senderName: senderName, body: text, relation: .itself).text(in: .yardlet)
        case .completedWork:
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
