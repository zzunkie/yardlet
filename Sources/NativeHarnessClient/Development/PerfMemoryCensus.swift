#if DEBUG
import Foundation

@MainActor
enum PerfMemoryCensus {
    enum Category: String, CaseIterable, Sendable {
        case taskSurfaceHosting
        case conversationTurnHosting
        case conversationTurnController
        case conversationTurnView
        case transcriptProseContainer
        case transcriptProseTextView
        case transcriptProseLayoutManager
    }

    static let argument = "--ui-fixture-perf-memory-census"
    static let isEnabled = CommandLine.arguments.contains(argument)

    private struct Weak {
        weak var object: AnyObject?
    }

    private struct Tally {
        var live: [ObjectIdentifier: Weak] = [:]
        var created = 0
        var released = 0
    }

    private static var tallies: [Category: Tally] = [:]

    static func track(_ object: AnyObject?, _ category: Category) {
        guard isEnabled, let object else { return }
        track(object, in: &tallies[category, default: Tally()])
    }

    private static func track(_ object: AnyObject, in tally: inout Tally) {
        let id = ObjectIdentifier(object)
        if let existing = tally.live[id] {
            if existing.object === object { return }
            tally.released += 1
        }
        tally.live[id] = Weak(object: object)
        tally.created += 1
    }

    static func snapshot() -> [String: [String: Int]] {
        var result: [String: [String: Int]] = [:]
        for category in Category.allCases {
            var tally = tallies.removeValue(forKey: category) ?? Tally()
            let before = tally.live.count
            tally.live = tally.live.filter { $0.value.object != nil }
            tally.released += before - tally.live.count
            if isEnabled { tallies[category] = tally }
            result[category.rawValue] = ["created": tally.created, "live": tally.live.count, "released": tally.released]
        }
        return result
    }
}
#endif
