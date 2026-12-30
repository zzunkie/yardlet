import Foundation

struct WindowVisit: Codable, Hashable, Sendable {
    var tab: UUID?
    var item: WindowItem
}

struct WindowVisitHistory: Codable, Equatable, Sendable {
    private(set) var back: [WindowVisit] = []
    private(set) var forward: [WindowVisit] = []
    var limit = 50

    mutating func noteVisit(from old: WindowVisit, to new: WindowVisit) {
        guard old != new else { return }
        if back.last != old { back.append(old) }
        if back.count > limit { back.removeFirst(back.count - limit) }
        forward.removeAll()
    }

    func canStep(forward: Bool, from shown: WindowVisit, isVisitable: (WindowVisit) -> Bool) -> Bool {
        (forward ? self.forward : back).contains { $0 != shown && isVisitable($0) }
    }

    mutating func step(forward: Bool, from shown: WindowVisit, isVisitable: (WindowVisit) -> Bool) -> WindowVisit? {
        while let visit = forward ? self.forward.popLast() : back.popLast() {
            guard visit != shown, isVisitable(visit) else { continue }
            if forward { back.append(shown) } else { self.forward.append(shown) }
            return visit
        }
        return nil
    }
}
