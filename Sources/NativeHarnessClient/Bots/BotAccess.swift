import Foundation

enum BotAccessKind: String, CaseIterable, Equatable, Sendable {
    case projects
    case mail
    case calendar
    case web
}

struct BotAccess: Equatable, Sendable {
    private var grants: [BotAccessKind: BotAccessGrant]

    static let nothing = BotAccess(grants: [:])

    init(_ definition: BotDefinition) {
        var grants: [BotAccessKind: BotAccessGrant] = [:]
        for (key, grant) in definition.access where !grant.isNothing {
            let parts = key.split(separator: ".", maxSplits: 1).map(String.init)
            guard let kind = parts.first.flatMap(BotAccessKind.init(rawValue:)) else { continue }
            var merged = grants[kind] ?? .nothing
            if parts.count == 1 {
                merged.isAll = merged.isAll || grant.isAll
                merged.names.formUnion(grant.names)
            } else {
                merged.names.insert(parts[1])
            }
            grants[kind] = merged
        }
        self.grants = grants
    }

    private init(grants: [BotAccessKind: BotAccessGrant]) {
        self.grants = grants
    }

    func grant(_ kind: BotAccessKind) -> BotAccessGrant { grants[kind] ?? .nothing }

    func allows(_ kind: BotAccessKind) -> Bool { !grant(kind).isNothing }

    var readsMailOrCalendar: Bool { allows(.mail) || allows(.calendar) }

    var readsOutsideContent: Bool { readsMailOrCalendar || allows(.web) }

    var opensWebTools: Bool { allows(.web) && !readsMailOrCalendar }

    func allows(_ kind: BotAccessKind, named candidates: [String?]) -> Bool {
        let grant = grant(kind)
        if grant.isAll { return true }
        let wanted = Set(grant.names.map(Self.key))
        return candidates.contains { $0.map { wanted.contains(Self.key($0)) } ?? false }
    }

    private static func key(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
