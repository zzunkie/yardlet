import Foundation

struct RemoteForkAsks {
    struct Place: Hashable {
        var taskID: String
        var turnID: String?
        var activity: Int64?
    }

    private var underWay: Set<String> = []
    private var unanswered: [Place: String] = [:]

    mutating func begin(_ place: Place) -> String? {
        guard underWay.insert(place.taskID).inserted else { return nil }
        let id = unanswered[place] ?? UUID().uuidString
        unanswered[place] = id
        return id
    }

    mutating func end(_ place: Place, isAnswered: Bool) {
        underWay.remove(place.taskID)
        if isAnswered { unanswered[place] = nil }
    }
}
