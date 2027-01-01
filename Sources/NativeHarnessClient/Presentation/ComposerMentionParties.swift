import Foundation

enum ComposerMentionSection: Int, CaseIterable, Comparable, Sendable {
    case otherAI
    case bots
    case tasks
    case files

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    init(_ kind: BotParty.Kind) {
        switch kind {
        case .otherAI: self = .otherAI
        case .bot, .personalAgent: self = .bots
        case .task: self = .tasks
        }
    }

    var title: String {
        switch self {
        case .otherAI: L10n.string("Other AI")
        case .bots: L10n.string("Bots")
        case .tasks: L10n.string("Tasks")
        case .files: L10n.string("Files")
        }
    }
}

enum ComposerMentionParties {
    static let perSection = 4

    static func matching(_ parties: [BotParty], query: String) -> [BotParty] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let scored = parties.enumerated().compactMap { index, party -> (BotParty, Int, Int)? in
            guard let score = score(party.name, query: query) else { return nil }
            return (party, score, index)
        }
        var counts: [ComposerMentionSection: Int] = [:]
        return scored.sorted { left, right in
            let sections = (ComposerMentionSection(left.0.kind), ComposerMentionSection(right.0.kind))
            if sections.0 != sections.1 { return sections.0 < sections.1 }
            return (left.1, left.2) < (right.1, right.2)
        }.compactMap { entry in
            let section = ComposerMentionSection(entry.0.kind)
            counts[section, default: 0] += 1
            return counts[section, default: 0] <= perSection ? entry.0 : nil
        }
    }

    static func available(_ parties: [BotParty], text: String, typing token: ComposerMentionToken) -> [BotParty] {
        let called = called(parties, text: text, typing: token)
        guard called.count < BotGroupCalls.maximumCallees else { return [] }
        return parties.filter { party in !called.contains(where: party.sameParty) }
    }

    static func isFull(_ parties: [BotParty], text: String, typing token: ComposerMentionToken) -> Bool {
        called(parties, text: text, typing: token).count >= BotGroupCalls.maximumCallees
    }

    private static func called(_ parties: [BotParty], text: String, typing token: ComposerMentionToken) -> [BotParty] {
        let value = text as NSString
        let range = NSRange(location: token.location, length: token.length)
        let rest = range.location >= 0 && NSMaxRange(range) <= value.length
            ? value.replacingCharacters(in: range, with: " ") : text
        return BotMentions.callees(in: rest, among: parties, owner: nil)
    }

    static func sections(_ parties: [BotParty]) -> [(section: ComposerMentionSection, parties: [BotParty])] {
        ComposerMentionSection.allCases.compactMap { section in
            let members = parties.filter { ComposerMentionSection($0.kind) == section }
            return members.isEmpty ? nil : (section, members)
        }
    }

    static func replacing(_ token: ComposerMentionToken, with party: BotParty,
                          in text: String) -> (text: String, caret: Int)? {
        let value = text as NSString
        let range = NSRange(location: token.location, length: token.length)
        guard range.location >= 0, NSMaxRange(range) <= value.length else { return nil }
        let inserted = BotMentions.token(for: party) + " "
        var replaced = value.replacingCharacters(in: range, with: inserted)
        let after = token.location + (inserted as NSString).length
        if after < (replaced as NSString).length, (replaced as NSString).character(at: after) == unichar(UInt8(ascii: " ")) {
            replaced = (replaced as NSString).replacingCharacters(in: NSRange(location: after, length: 1), with: "")
        }
        return (replaced, after)
    }

    private static func score(_ name: String, query: String) -> Int? {
        guard !query.isEmpty else { return 2 }
        if name.range(of: query, options: [.caseInsensitive, .anchored]) != nil { return 0 }
        if name.range(of: query, options: .caseInsensitive) != nil { return 1 }
        return nil
    }
}

struct ComposerMentionChoices: Equatable {
    var parties: [BotParty]
    var fileCount: Int
    var highlight = 0
    var isFull = false

    var count: Int { parties.count + fileCount }
    var showsFullNote: Bool { isFull && NewDesign.isOn }
    var highlightedParty: BotParty? { parties.indices.contains(highlight) ? parties[highlight] : nil }
    var fileHighlight: Int? { highlight >= parties.count && highlight < count ? highlight - parties.count : nil }

    mutating func move(by offset: Int) {
        guard count > 0 else { return }
        highlight = (highlight + offset % count + count) % count
    }
}
