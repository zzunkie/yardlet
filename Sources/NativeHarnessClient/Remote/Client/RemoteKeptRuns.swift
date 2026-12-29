import YardletRemote

struct RemoteKeptRuns {
    typealias Run = RemoteConversationItems.Run

    private(set) var runs: [Run] = []

    func run(containing itemID: String) -> Run? {
        runs.first { run in run.items.contains { $0.id == itemID } }
    }

    func holds(suggestion id: String) -> Bool {
        runs.contains { run in run.items.contains { $0.suggestionId == id } }
    }

    var holdsUnfinished: Bool {
        runs.contains { run in run.items.contains { $0.status == "running" || $0.status == "pending" } }
    }

    mutating func resume(_ held: [Run], before page: [RemoteItem], hasOlder: Bool) {
        runs += held
        giveWay(to: page, hasOlder: hasOlder)
    }

    @discardableResult
    mutating func giveWay(to page: [RemoteItem], hasOlder: Bool) -> Bool {
        guard !runs.isEmpty else { return false }
        if page.isEmpty, hasOlder { return false }
        guard hasOlder, let first = page.first?.turnId, let start = runs.firstIndex(where: { $0.turnID == first }) else {
            runs = []
            return false
        }
        runs.removeSubrange(start...)
        return true
    }
}
