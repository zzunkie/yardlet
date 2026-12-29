import Foundation

struct AgentReadingPlaces {
    struct Newest: Equatable {
        var messageID: String?
        var asking: Set<String> = []

        func brings(moreThan earlier: Newest) -> Bool {
            messageID != earlier.messageID || !asking.isSubset(of: earlier.asking)
        }
    }

    struct Place: Equatable {
        var messageID: String
        var into: Double
        var height: Double
        var newest: Newest

        func holds(among ids: [String], newest: Newest) -> Bool {
            ids.contains(messageID) && !newest.brings(moreThan: self.newest)
        }
    }

    private var places: [PersonalAgentIdentity: Place] = [:]

    mutating func leave(_ identity: PersonalAgentIdentity, at place: Place?) { places[identity] = place }

    mutating func come(to identity: PersonalAgentIdentity, isUnread: Bool) -> Place? {
        let place = places.removeValue(forKey: identity)
        return isUnread ? nil : place
    }
}

extension AgentReadingPlaces.Newest {
    init(of rows: [AgentMessage]) {
        self.init(messageID: rows.last?.message.id,
                  asking: Set(rows.filter { $0.request != nil || $0.option != nil }.map(\.message.id)))
    }
}
