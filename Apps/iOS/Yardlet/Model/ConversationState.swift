import Foundation
import Observation
import YardletMobileCore
import YardletRemote

@MainActor
@Observable
final class ConversationState {
    struct Turn: Identifiable, Equatable {
        let id: ObjectIdentifier
        let run: RemoteConversationItems.Run
        let turnID: String
        let version: Int
        let items: [RemoteItem]

        static func == (lhs: Turn, rhs: Turn) -> Bool { lhs.id == rhs.id && lhs.version == rhs.version }

        var header: RemoteItem? { items.first { $0.kind == .turn } }
    }

    let taskID: String
    private(set) var turns: [Turn] = []
    private(set) var queued: [RemoteItem] = []
    private(set) var isLoaded = false
    private(set) var isGone = false
    private(set) var hasOlder = false
    private(set) var isLoadingOlder = false
    private(set) var details: [String: RemoteItemDetail] = [:]
    private(set) var latestUsageLimitID: String?
    var openedWork: Set<String> = []

    @ObservationIgnored private(set) var cursor: String?
    @ObservationIgnored private var items = RemoteConversationItems()
    @ObservationIgnored private var drawn: [ObjectIdentifier: Turn] = [:]
    @ObservationIgnored private var loadingDetails: Set<String> = []

    init(taskID: String) {
        self.taskID = taskID
    }

    func load(_ page: [RemoteItem], cursor: String?, hasOlder: Bool) {
        items.replace(with: page)
        drawn = [:]
        self.cursor = cursor
        self.hasOlder = hasOlder
        isLoaded = true
        isLoadingOlder = false
        publish()
    }

    func prepend(_ page: [RemoteItem], cursor: String?, hasOlder: Bool) {
        items.prepend(page)
        self.cursor = cursor
        self.hasOlder = hasOlder
        isLoadingOlder = false
        publish()
    }

    func apply(_ changes: [RemoteChange]) -> Bool {
        guard items.apply(changes) else { return false }
        publish()
        return true
    }

    func setLoadingOlder(_ loading: Bool) {
        isLoadingOlder = loading
    }

    func markGone() {
        isGone = true
        isLoaded = true
    }

    func beginLoadingDetail(_ itemID: String) -> Bool {
        guard details[itemID] == nil, !loadingDetails.contains(itemID) else { return false }
        loadingDetails.insert(itemID)
        return true
    }

    func cancelLoadingDetail(_ itemID: String) {
        loadingDetails.remove(itemID)
    }

    func setDetail(_ detail: RemoteItemDetail, for itemID: String) {
        loadingDetails.remove(itemID)
        details[itemID] = detail
    }

    func item(_ itemID: String) -> RemoteItem? {
        guard let run = items.run(containing: itemID) else { return nil }
        let id = ObjectIdentifier(run)
        return turns.first { $0.id == id }?.items.first { $0.id == itemID }
    }

    var pendingRequests: [RemoteItem] {
        guard let last = turns.last else { return [] }
        return last.items.filter { $0.kind == .approval && $0.status == "pending" }
    }

    private func publish() {
        var turns: [Turn] = []
        var queued: [RemoteItem] = []
        var drawn: [ObjectIdentifier: Turn] = [:]
        turns.reserveCapacity(items.runs.count)
        for run in items.runs {
            let id = ObjectIdentifier(run)
            let turn: Turn
            if let previous = self.drawn[id], previous.version == run.version {
                turn = previous
            } else {
                turn = Turn(id: id, run: run, turnID: run.turnID, version: run.version, items: run.items.filter { $0.queued != true })
            }
            drawn[id] = turn
            if !turn.items.isEmpty { turns.append(turn) }
        }
        if let last = items.runs.last { queued = last.items.filter { $0.queued == true } }
        let latestUsageLimitID = MobileHarnessSwitchRules.latestUsageLimitItemID(in: items.runs.map(\.items))
        self.drawn = drawn
        if turns != self.turns { self.turns = turns }
        if queued != self.queued { self.queued = queued }
        if latestUsageLimitID != self.latestUsageLimitID { self.latestUsageLimitID = latestUsageLimitID }
    }
}
