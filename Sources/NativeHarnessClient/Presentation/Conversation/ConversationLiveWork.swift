import Foundation

struct ConversationLiveWork: Equatable {
    enum Activity: Equatable {
        case working
        case thinking
        case running(ConversationLineWords)
        case waitingForApproval
        case waitingForAnswer
        case reconnecting(String)

        var text: String {
            switch self {
            case .working: L10n.string("Working")
            case .thinking: L10n.string("Thinking")
            case let .running(words): words.text
            case .waitingForApproval: L10n.string("Awaiting approval")
            case .waitingForAnswer: L10n.string("Waiting for your answer")
            case let .reconnecting(status): status
            }
        }

        var isProviderWorking: Bool {
            switch self {
            case .working, .thinking, .running: true
            case .waitingForApproval, .waitingForAnswer, .reconnecting: false
            }
        }

        var isWaitingOnPerson: Bool {
            self == .waitingForApproval || self == .waitingForAnswer
        }

        var mark: Mark {
            switch self {
            case .thinking: .thinking
            case .working, .running: .working
            case .waitingForApproval, .waitingForAnswer: .waitingOnPerson
            case .reconnecting: .reconnecting
            }
        }
    }

    enum Mark: Equatable {
        case thinking
        case working
        case waitingOnPerson
        case reconnecting
    }

    struct ThinkingPreview: Equatable, Sendable {
        let itemID: String
        let text: String
    }

    let activity: Activity
    let steps: Int
    let items: [ConversationItem]
    var completedSummary: String? = nil
    var thinkingPreview: ThinkingPreview? = nil

    var thoughtID: String? {
        guard let last = items.last, ConversationWorkGrouping.showsThought(last),
              activity == .thinking || Self.isStreamingThought(last) else { return nil }
        return last.id
    }

    static func make(_ turn: ConversationTurn, harness: HarnessKind, workspaceURL: URL?,
                     stepsBefore: Int = 0) -> ConversationLiveWork? {
        guard turn.status == .running else { return nil }
        let runs = ConversationWorkGrouping.runs(turn.work)
        let live = liveRun(runs, keepsFinishedThought: keepsFinishedThought(turn))
        let steps = stepsBefore + turn.work.filter { ConversationWorkSummary.category(of: $0) != nil }.count
        let currentActivity = activity(turn, liveItems: live, harness: harness, workspaceURL: workspaceURL)
        return ConversationLiveWork(
            activity: currentActivity,
            steps: steps,
            items: live,
            completedSummary: completedSummary(for: live, harness: harness),
            thinkingPreview: thinkingPreview(liveItems: live, activity: currentActivity)
        )
    }

    static func listedRuns(_ turn: ConversationTurn) -> [ConversationWorkGrouping.Run] {
        let runs = ConversationWorkGrouping.runs(turn.work)
        guard turn.status == .running, !liveRun(runs, keepsFinishedThought: keepsFinishedThought(turn)).isEmpty
        else { return runs }
        return Array(runs.dropLast())
    }

    private static func keepsFinishedThought(_ turn: ConversationTurn) -> Bool {
        turn.progress == .thinking && turn.requests.isEmpty && turn.answers.isEmpty
    }

    private static func liveRun(_ runs: [ConversationWorkGrouping.Run],
                                keepsFinishedThought: Bool) -> [ConversationItem] {
        func isLiveThought(_ item: ConversationItem?) -> Bool {
            guard let item, ConversationWorkGrouping.showsThought(item) else { return false }
            return isStreamingThought(item) || keepsFinishedThought
        }
        return switch runs.last {
        case let .single(item)? where item.phase == .running && ConversationWorkSummary.category(of: item) != nil:
            [item]
        case let .single(item)? where isLiveThought(item):
            [item]
        case let .group(items)? where items.contains(where: { $0.phase == .running }) || isLiveThought(items.last):
            items
        default:
            []
        }
    }

    private static func activity(
        _ turn: ConversationTurn, liveItems: [ConversationItem], harness: HarnessKind, workspaceURL: URL?
    ) -> Activity {
        if let oldest = turn.requests.first {
            return oldest.form == nil ? .waitingForApproval : .waitingForAnswer
        }
        if case let .reconnecting(status) = turn.progress { return .reconnecting(status) }
        if let running = liveItems.last(where: { $0.phase == .running }),
           let words = words(for: running, harness: harness, workspaceURL: workspaceURL) {
            return .running(words)
        }
        if turn.progress == .thinking { return .thinking }
        if let last = turn.work.last, isStreamingThought(last) { return .thinking }
        return .working
    }

    private static func isStreamingThought(_ item: ConversationItem) -> Bool {
        if case let .reasoning(_, _, isStreaming) = item.kind { return isStreaming }
        return false
    }

    static func thoughtText(of item: ConversationItem) -> String? {
        guard case let .reasoning(summary, detail, _) = item.kind else { return nil }
        let parts = [summary, detail]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }

    static func thinkingExcerpt(from text: String, maxLines: Int = 3, maxCharacters: Int = 180) -> String? {
        guard maxLines > 0, maxCharacters > 0, !text.isEmpty else { return nil }
        var collectedLines: [Substring] = []
        var usedUnits = 0
        var clippedWithinLine = false
        var cursor = text.endIndex

        while cursor > text.startIndex, collectedLines.count < maxLines {
            while cursor > text.startIndex {
                let prev = text.index(before: cursor)
                if text[prev].isNewline { cursor = prev } else { break }
            }
            guard cursor > text.startIndex else { break }

            let remainingUnits = maxCharacters - usedUnits - (collectedLines.isEmpty ? 0 : 1)
            guard remainingUnits > 0 else { break }

            let lineEnd = cursor
            var trimmedEnd = lineEnd
            var foundNonWhitespace = false
            var lineUnits = 0
            var lineStart = lineEnd
            var hitBudget = false

            while lineStart > text.startIndex {
                let prev = text.index(before: lineStart)
                let character = text[prev]
                if character.isNewline { break }
                if !foundNonWhitespace {
                    if character.isWhitespace {
                        trimmedEnd = prev
                        lineStart = prev
                        continue
                    }
                    foundNonWhitespace = true
                }
                let weight = displayUnitWeight(of: character)
                if lineUnits + weight > remainingUnits {
                    hitBudget = hasEarlierContentOnLine(in: text, before: lineStart)
                    break
                }
                lineUnits += weight
                lineStart = prev
            }

            if !foundNonWhitespace {
                cursor = lineStart
                continue
            }

            var slice = text[lineStart..<trimmedEnd]
            if hitBudget {
                if let boundary = slice.firstIndex(where: { $0.isWhitespace }),
                   slice.distance(from: slice.startIndex, to: boundary) <= 24 {
                    let after = slice.index(after: boundary)
                    if after < slice.endIndex { slice = slice[after...] }
                }
                slice = trimLeadingSpaces(slice)
                if !slice.isEmpty {
                    collectedLines.append(slice)
                    clippedWithinLine = true
                }
                break
            } else {
                slice = trimLeadingSpaces(slice)
                if !slice.isEmpty {
                    collectedLines.append(slice)
                    usedUnits += lineUnits + (collectedLines.count > 1 ? 1 : 0)
                }
                cursor = lineStart
            }
        }

        guard !collectedLines.isEmpty else { return nil }
        let joined = collectedLines.reversed().joined(separator: "\n")
        return clippedWithinLine ? "…" + joined : joined
    }

    private static func hasEarlierContentOnLine(in text: String, before index: String.Index) -> Bool {
        var cursor = index
        var inspected = 0
        while cursor > text.startIndex, inspected < 64 {
            let prev = text.index(before: cursor)
            let character = text[prev]
            if character.isNewline { return false }
            if !character.isWhitespace { return true }
            cursor = prev
            inspected += 1
        }
        return cursor > text.startIndex && inspected >= 64
    }

    private static func trimLeadingSpaces(_ substring: Substring) -> Substring {
        var start = substring.startIndex
        while start < substring.endIndex, substring[start].isWhitespace {
            start = substring.index(after: start)
        }
        return substring[start...]
    }

    private static func displayUnitWeight(of character: Character) -> Int {
        guard let scalar = character.unicodeScalars.first else { return 1 }
        switch scalar.value {
        case 0x1100...0x11FF, 0x2E80...0x9FFF, 0xAC00...0xD7AF,
             0xF900...0xFAFF, 0xFE10...0xFE6F, 0xFF00...0xFF60, 0x20000...0x2FA1F:
            return 2
        default:
            return 1
        }
    }

    private static func completedSummary(for liveItems: [ConversationItem], harness: HarnessKind) -> String? {
        let completedCalls = liveItems.filter {
            $0.phase != .running && ConversationWorkSummary.category(of: $0) != nil
        }
        guard !completedCalls.isEmpty else { return nil }
        let title = ConversationWorkSummary.title(for: completedCalls, harness: harness)
        return title.isEmpty ? nil : title
    }

    private static func thinkingPreview(
        liveItems: [ConversationItem], activity: Activity
    ) -> ThinkingPreview? {
        guard activity == .thinking else { return nil }
        guard let candidate = liveItems.last(where: ConversationWorkGrouping.showsThought),
              let text = thoughtText(of: candidate) else { return nil }
        return ThinkingPreview(itemID: candidate.id, text: text)
    }

    static func words(for item: ConversationItem, harness: HarnessKind, workspaceURL: URL?) -> ConversationLineWords? {
        switch item.kind {
        case let .command(command):
            ConversationLineWording.command(command, phase: .running, harness: harness).first
        case let .tool(tool):
            ConversationLineWording.tool(tool, phase: .running, harness: harness, workspaceURL: workspaceURL)
        case .fileChange:
            ConversationWorkSummary.header(for: [item], harness: harness)
        default:
            nil
        }
    }

    static func detail(steps: Int, elapsed: String?) -> String {
        var parts: [String] = []
        if steps > 0 { parts.append(steps == 1 ? L10n.string("1 step") : L10n.format("%lld steps", steps)) }
        if let elapsed { parts.append(elapsed) }
        return parts.joined(separator: " · ")
    }
}
