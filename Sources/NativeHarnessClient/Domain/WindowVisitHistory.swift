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

    mutating func rewrite(_ transform: (WindowItem) -> WindowItem?) {
        func rewritten(_ list: [WindowVisit]) -> [WindowVisit] {
            var kept: [WindowVisit] = []
            for visit in list {
                guard let item = transform(visit.item) else { continue }
                let next = WindowVisit(tab: visit.tab, item: item)
                if kept.last != next { kept.append(next) }
            }
            return kept
        }
        back = rewritten(back)
        forward = rewritten(forward)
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
