import Foundation

enum ShellStop: Hashable, Sendable {
    case tasks
    case mail(MailThreadKey?)
    case calendar
    case notes(String?)

    var section: ShellSection {
        switch self {
        case .tasks: .tasks
        case .mail: .mail
        case .calendar: .calendar
        case .notes: .notes
        }
    }
}

struct ShellHistory: Equatable {
    struct Place: Equatable {
        var stop: ShellStop
        var task: WindowItem
    }

    enum Step: Equatable {
        case tasks
        case stop(ShellStop, movesTasks: Bool)
    }

    static let limit = 50

    private(set) var back: [Step] = []
    private(set) var forward: [Step] = []
    private var shown: Place?

    mutating func observe(_ place: Place) {
        defer { shown = place }
        guard let old = shown, old != place else { return }
        let step: Step
        if old.stop != place.stop {
            if old.stop == .notes(nil), place.stop.section == .notes { return }
            step = .stop(old.stop, movesTasks: old.task != place.task && place.stop == .tasks)
        } else if place.stop == .tasks {
            step = .tasks
        } else {
            return
        }
        back.append(step)
        if back.count > Self.limit { back.removeFirst(back.count - Self.limit) }
        forward.removeAll()
    }

    mutating func settle(at place: Place) { shown = place }

    mutating func reset(at place: Place) {
        back.removeAll()
        forward.removeAll()
        shown = place
    }

    func canGoBack(at place: Place, tasksCanGoBack: Bool) -> Bool {
        back.contains { $0 != .tasks || tasksCanGoBack } || (back.isEmpty && place.stop == .tasks && tasksCanGoBack)
    }

    func canGoForward(at place: Place, tasksCanGoForward: Bool) -> Bool {
        forward.contains { $0 != .tasks || tasksCanGoForward } || (forward.isEmpty && place.stop == .tasks && tasksCanGoForward)
    }

    mutating func goBack(from place: Place, tasksCanGoBack: Bool) -> Step? {
        if back.isEmpty { return place.stop == .tasks && tasksCanGoBack ? .tasks : nil }
        while let step = back.popLast() {
            switch step {
            case .tasks:
                guard tasksCanGoBack else { continue }
                forward.append(.tasks)
            case let .stop(_, movesTasks):
                forward.append(.stop(place.stop, movesTasks: movesTasks))
            }
            return step
        }
        return nil
    }

    mutating func goForward(from place: Place, tasksCanGoForward: Bool) -> Step? {
        if forward.isEmpty { return place.stop == .tasks && tasksCanGoForward ? .tasks : nil }
        while let step = forward.popLast() {
            switch step {
            case .tasks:
                guard tasksCanGoForward else { continue }
                back.append(.tasks)
            case let .stop(_, movesTasks):
                back.append(.stop(place.stop, movesTasks: movesTasks))
            }
            return step
        }
        return nil
    }
}
