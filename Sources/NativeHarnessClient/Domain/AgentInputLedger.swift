import Foundation

final class AgentInputLedger: @unchecked Sendable {
    static let leadTime: TimeInterval = 0.5
    static let settleTime: TimeInterval = 2
    static let longestAction: TimeInterval = 600

    private struct Span {
        var start: Date
        var end: Date
    }

    private let lock = NSLock()
    private var open: [String: Date] = [:]
    private var closed: [Span] = []
    private var personInput: Date?

    func began(_ key: String, at time: Date = Date()) {
        lock.withLock { open[key] = open[key] ?? time }
    }

    func ended(_ key: String, at time: Date = Date()) {
        lock.withLock {
            guard let start = open.removeValue(forKey: key) else { return }
            closed.append(Span(start: start, end: time))
        }
    }

    func endAll(prefix: String, at time: Date = Date()) {
        lock.withLock {
            for (key, start) in open where key.hasPrefix(prefix) {
                open[key] = nil
                closed.append(Span(start: start, end: time))
            }
        }
    }

    func personIdle(systemIdle: Double, at now: Date) -> Double {
        lock.withLock {
            open = open.filter { now.timeIntervalSince($0.value) <= Self.longestAction }
            closed.removeAll { now.timeIntervalSince($0.end) > Self.longestAction }
            let input = now.addingTimeInterval(-max(0, systemIdle))
            if isAgent(input, now: now) {
                return personInput.map { max(0, now.timeIntervalSince($0)) } ?? .infinity
            }
            if personInput.map({ input > $0 }) ?? true { personInput = input }
            return systemIdle
        }
    }

    private func isAgent(_ input: Date, now: Date) -> Bool {
        open.values.contains { input >= $0.addingTimeInterval(-Self.leadTime) && now.timeIntervalSince($0) < Self.longestAction }
            || closed.contains {
                input >= $0.start.addingTimeInterval(-Self.leadTime) && input <= $0.end.addingTimeInterval(Self.settleTime)
            }
    }
}

enum ComputerUseInput {
    private static let genericKinds: Set<String> = ["", "mcp", "tool", "other", "mcptoolcall", "dynamictoolcall"]

    static func acts(kind: String, title: String) -> Bool {
        if matchesToolName(kind) { return true }
        guard genericKinds.contains(kind.lowercased()) else { return false }
        if !title.contains(where: \.isWhitespace) {
            return matchesToolName(title)
        }
        if title.hasPrefix("Run ") {
            let token = title.dropFirst(4)
            return !token.isEmpty && !token.contains(where: \.isWhitespace)
                && token.lowercased().hasPrefix("mcp_") && matchesToolName(String(token))
        }
        let parts = title.components(separatedBy: " · ")
        if parts.count == 2,
           !parts[0].isEmpty, !parts[1].isEmpty,
           !parts[0].contains(where: \.isWhitespace), !parts[1].contains(where: \.isWhitespace) {
            return matchesToolName(parts[0])
        }
        return false
    }

    private static func matchesToolName(_ name: String) -> Bool {
        let letters = name.lowercased().filter(\.isLetter)
        return letters.contains("computeruse") || letters == "computer"
    }
}
