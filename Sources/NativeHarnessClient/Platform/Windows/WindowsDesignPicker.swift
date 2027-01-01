import Foundation

struct WindowsDesignPickerRoom: Equatable {
    static let widestPresenter: Double = 1600
    static let tallestPresenter: Double = 756
    static let roomyWindow: Double = 760
    static let largestText = 1.5
    static let margin: Double = 12
    static let leastMiddle: Double = 120
    static let leastBeside: Double = 300

    let width: Double
    let height: Double
    let isFolded: Bool
    let text: Double

    init(window: CGSize, chip: ClosedRange<Double>, scale: Double, text: Double, hasHarnesses: Bool) {
        let scale = scale.isFinite && scale > 0 ? scale : 1
        let text = min(max(text, 1), Self.largestText), isLarge = text >= Self.largestText
        isFolded = hasHarnesses && (isLarge || Double(window.width) / scale < Self.roomyWindow)
        self.text = text
        let room = Self.widest(in: Double(window.width)) / scale
        width = max(0, min(Double(DesignPickerMetrics.width) * (isFolded ? 1 : text), room).rounded(.down))
        let beside = max(chip.lowerBound, Double(window.height) - chip.upperBound) - 2 * Self.margin
        let tall = beside >= Self.leastBeside * scale ? beside : Double(window.height) - 2 * Self.margin
        height = max(0, min(tall, Self.tallestPresenter) / scale)
    }

    var harnessWidth: Double { Double(DesignPickerMetrics.harnessWidth) * text }
    var foot: Double { (Double(DesignPickerMetrics.foot) + 1) * (isFolded ? 2 : 1) * text }

    func middle(hasRecents: Bool, hasFoot: Bool, note: Double = 0) -> Double {
        let recents = hasRecents ? Double(DesignPickerMetrics.recent) * text + 25 : 0
        return min(Double(DesignPickerMetrics.middleMaximumHeight) * text,
                   max(Self.leastMiddle, height - recents - (hasFoot ? foot : 0) - note))
    }

    func whole(hasFoot: Bool, note: Double = 0) -> Double { max(Self.leastMiddle, height - (hasFoot ? foot : 0) - note) }

    static func widest(in window: Double) -> Double { max(0, min(window, widestPresenter) - 2 * margin) }
}

struct WindowsDesignPickerMap: Equatable {
    enum Spot: Equatable { case recent(Int), harness(Int), search, model(Int) }
    enum Key: CaseIterable { case up, down, left, right, home, end }
    enum Step: Equatable { case to(Spot), effort(Int) }

    var recents = 0
    var harnesses = 0
    var models = 0
    var showsSearch = false
    var isFolded = false
    var chosenHarness = 0
    var chosenModel: Int?

    private var hasColumns: Bool { harnesses > 0 && !isFolded }
    private var firstModel: Spot? { showsSearch ? .search : models > 0 ? .model(0) : nil }
    private var harness: Spot? { harnesses > 0 ? .harness(min(chosenHarness, harnesses - 1)) : nil }
    private var model: Spot? { models > 0 ? .model(min(chosenModel ?? 0, models - 1)) : firstModel }
    private var recent: Spot? { recents > 0 ? .recent(0) : nil }

    var start: Spot? { model ?? harness ?? recent }

    func step(_ key: Key, from spot: Spot) -> Step? {
        switch spot {
        case let .recent(index):
            let back: Key = isFolded ? .up : .left, on: Key = isFolded ? .down : .right
            if let next = Self.next(key, back: back, on: on, from: index, of: recents) { return .to(.recent(next)) }
            return key == .down ? (isFolded ? harness ?? model : model ?? harness).map(Step.to) : nil
        case let .harness(index):
            if let next = Self.next(key, from: index, of: harnesses) { return .to(.harness(next)) }
            switch key {
            case .up: return recent.map(Step.to)
            case .down: return isFolded ? firstModel.map(Step.to) : nil
            case .right: return hasColumns ? model.map(Step.to) : nil
            default: return nil
            }
        case .search:
            if key == .down { return models > 0 ? .to(.model(0)) : nil }
            return key == .up ? aboveModels.map(Step.to) : nil
        case let .model(index):
            if let next = Self.next(key, from: index, of: models) { return .to(.model(next)) }
            switch key {
            case .up: return (showsSearch ? .search : aboveModels).map(Step.to)
            case .left: return hasColumns ? harness.map(Step.to) : .effort(-1)
            case .right: return hasColumns ? nil : .effort(1)
            default: return nil
            }
        }
    }

    private var aboveModels: Spot? { isFolded && harnesses > 0 ? .harness(harnesses - 1) : recent }

    private static func next(_ key: Key, back: Key = .up, on: Key = .down, from index: Int, of count: Int) -> Int? {
        let next: Int
        switch key {
        case back: next = index - 1
        case on: next = index + 1
        case .home: next = 0
        case .end: next = count - 1
        default: return nil
        }
        return (0..<count).contains(next) ? next : nil
    }

    static func recent(number: Int, of count: Int, isTyping: Bool, search: String) -> Int? {
        guard !isTyping, search.isEmpty, (1...3).contains(number), number <= count else { return nil }
        return number - 1
    }
}
