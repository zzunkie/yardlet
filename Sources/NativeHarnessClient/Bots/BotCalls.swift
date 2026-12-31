import Foundation

struct BotParty: Hashable, Sendable {
    enum Kind: String, Hashable, Sendable, CaseIterable {
        case otherAI = "other-ai"
        case bot
        case personalAgent = "personal-agent"
        case task
    }

    var kind: Kind
    var id: String
    var name: String

    var key: String { kind.rawValue + ":" + id }

    static func bot(_ id: String, name: String) -> BotParty { BotParty(kind: .bot, id: id, name: name) }
    static func task(_ id: String, name: String) -> BotParty { BotParty(kind: .task, id: id, name: name) }

    func sameParty(_ other: BotParty) -> Bool { kind == other.kind && id == other.id }

    static func owner(ofChain chainID: String) -> BotParty? {
        for kind in [Kind.bot, .task] where chainID.hasPrefix(kind.rawValue + ":") {
            let id = String(chainID.dropFirst(kind.rawValue.count + 1))
            return id.isEmpty ? nil : BotParty(kind: kind, id: id, name: "")
        }
        return nil
    }
}

enum BotCalleeStatus: String, Equatable, Sendable {
    case waiting
    case answered
    case failed
    case held
    case stopped

    var isOpen: Bool { self == .waiting || self == .held }
}

struct BotCallee: Equatable, Sendable {
    var party: BotParty
    var round = 1
    var status: BotCalleeStatus = .waiting
    var reply: String?
    var repliedAt: Date?
    var callID = ""

    var isQuiet: Bool { status == .answered && (reply ?? "").isEmpty }
}

struct BotCall: Identifiable, Equatable, Sendable {
    var id = UUID().uuidString
    var conversation: BotParty
    var caller: BotParty?
    var text: String
    var chainID: String
    var createdAt: Date
    var callees: [BotCallee]
    var ownerReadAt: Date?

    var isFromPerson: Bool { caller == nil }
    var rounds: [Int] { Array(Set(callees.map(\.round))).sorted() }

    func callees(in round: Int) -> [BotCallee] { callees.filter { $0.round == round } }

    func involves(_ party: BotParty) -> Bool {
        conversation.sameParty(party) || caller?.sameParty(party) == true || callees.contains { $0.party.sameParty(party) }
    }
}

enum BotExchangeClaim: Equatable, Sendable {
    case allowed(count: Int)
    case paused
}

struct BotExchangeChain: Equatable, Sendable {
    var id: String
    var count: Int
    var pausedAt: Date?
    var updatedAt: Date

    static func key(for party: BotParty) -> String { party.key }
}

enum BotMentions {
    static func callees(in text: String, among parties: [BotParty], owner: BotParty?) -> [BotParty] {
        let value = text as NSString
        let ordered = parties.filter { !$0.name.isEmpty }.sorted { $0.name.count > $1.name.count }
        var found: [BotParty] = []
        var location = 0
        while location < value.length {
            let at = value.range(of: "@", range: NSRange(location: location, length: value.length - location))
            guard at.location != NSNotFound else { break }
            location = at.location + 1
            guard at.location == 0 || isBoundary(value.character(at: at.location - 1)) else { continue }
            for party in ordered {
                let name = party.name as NSString
                let end = location + name.length
                guard end <= value.length,
                      value.substring(with: NSRange(location: location, length: name.length))
                        .compare(party.name, options: [.caseInsensitive]) == .orderedSame,
                      end == value.length || isBoundary(value.character(at: end)) else { continue }
                if owner.map(party.sameParty) != true, !found.contains(where: party.sameParty) { found.append(party) }
                location = end
                break
            }
        }
        return found
    }

    static func token(for party: BotParty) -> String { "@" + party.name }

    private static func isBoundary(_ unit: unichar) -> Bool {
        guard let scalar = Unicode.Scalar(unit) else { return false }
        return CharacterSet.whitespacesAndNewlines.contains(scalar) || CharacterSet.punctuationCharacters.contains(scalar)
    }
}
