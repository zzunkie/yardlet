struct DesignHomeSteps: Equatable {
    enum Key { case up, down, left, right }

    static let event = "event"
    static let markAll = "mark all"

    var lines: [[String]] = []

    var first: String? { (lines.first { $0.first != Self.event } ?? lines.first)?.first }

    func place(of key: String) -> Int? { lines.firstIndex { $0.contains(key) } }

    func moved(_ key: Key, from held: String) -> String? {
        guard let line = place(of: held), let part = lines[line].firstIndex(of: held) else { return nil }
        switch key {
        case .up: return line > 0 ? lines[line - 1].first : nil
        case .down: return line + 1 < lines.count ? lines[line + 1].first : nil
        case .left: return part > 0 ? lines[line][part - 1] : nil
        case .right: return part + 1 < lines[line].count ? lines[line][part + 1] : nil
        }
    }

    func kept(_ key: String, at line: Int) -> String? {
        if place(of: key) != nil { return key }
        return lines.isEmpty ? nil : lines[min(line, lines.count - 1)].first
    }
}

enum DesignHomeCardPlace: Equatable {
    case beside
    case below

    static let spacing = 14.0
    static let rowSpacing = Double(DesignSpaceMetrics.s12)
    static let minimumWords = 220.0

    static func fitting(width: Double, actions: Double, scale: Double = 1) -> DesignHomeCardPlace {
        NewTaskHomeLayout.fitsBeside(width: width, actions: actions, spacing: spacing, minimumWords: minimumWords * scale)
            ? .beside : .below
    }
}

enum DesignHomeDateSize {
    static let least = 0.75

    static func fitting(words: Double, in room: Double) -> Double {
        let size = Double(DesignHomeMetrics.date)
        guard words > 0, room > 0, words > room else { return size }
        return max(size * least, (size * room / words).rounded(.down))
    }
}
