import Foundation
import YardletRemote

struct RemoteReadMarks {
    struct Mark: Equatable {
        let taskID: String
        let activity: Int64

        init(_ task: RemoteTask) {
            taskID = task.id
            activity = task.lastActivityAt
        }
    }

    enum Step: Equatable {
        case send(Mark)
        case wait(TimeInterval)
        case done
    }

    enum Answer {
        case settled
        case refusedForNow
        case lost
    }

    private(set) var unseen: Set<String> = []
    private(set) var waiting: [Mark] = []
    private(set) var sending: Mark?
    private var asked: [String: Int64] = [:]
    private var pace: RemoteRateBucket

    init(isQuick: Bool = false, now: Date = SteadyTime.now) {
        pace = Self.pace(isQuick: isQuick, now: now)
    }

    static func isUnread(_ task: RemoteTask) -> Bool { task.unread || task.attention == .unread }

    private static func pace(isQuick: Bool, now: Date) -> RemoteRateBucket {
        isQuick ? RemoteRateBucket(capacity: 10, perSecond: 5, now: now)
            : RemoteRateBucket(capacity: 4, perSecond: 1.0 / 6, now: now)
    }

    mutating func setPace(isQuick: Bool, now: Date = SteadyTime.now) {
        pace = Self.pace(isQuick: isQuick, now: now)
    }

    mutating func listed(_ task: RemoteTask, before: RemoteTask?) {
        guard Self.isUnread(task) else { return forget(task.id) }
        if let before, Self.isUnread(before) {
            guard let activity = asked[task.id], activity != task.lastActivityAt else { return }
        } else if before?.lastActivityAt == task.lastActivityAt {
            return
        }
        forget(task.id)
        unseen.insert(task.id)
    }

    mutating func forget(_ taskID: String) {
        unseen.remove(taskID)
        asked[taskID] = nil
        waiting.removeAll { $0.taskID == taskID }
    }

    mutating func readLater(_ taskID: String) {
        unseen.insert(taskID)
    }

    mutating func ask(_ task: RemoteTask) {
        guard Self.isUnread(task) else { return }
        let mark = Mark(task)
        unseen.remove(task.id)
        asked[task.id] = mark.activity
        waiting.removeAll { $0.taskID == task.id && $0 != mark }
        if mark != sending, !waiting.contains(mark) { waiting.append(mark) }
    }

    mutating func next(in tasks: [RemoteTask], now: Date = SteadyTime.now) -> Step {
        while let mark = waiting.first {
            guard tasks.contains(where: { Self.isUnread($0) && Mark($0) == mark }) else {
                waiting.removeFirst()
                continue
            }
            guard pace.take(now: now) else { return .wait(1 / pace.perSecond) }
            waiting.removeFirst()
            sending = mark
            return .send(mark)
        }
        return .done
    }

    mutating func answered(_ answer: Answer, now: Date = SteadyTime.now) {
        guard let mark = sending else { return }
        sending = nil
        guard answer != .settled else { return }
        if answer == .refusedForNow { pace.spend(pace.capacity, now: now) }
        if asked[mark.taskID] == mark.activity, !waiting.contains(mark) { waiting.insert(mark, at: 0) }
    }
}
