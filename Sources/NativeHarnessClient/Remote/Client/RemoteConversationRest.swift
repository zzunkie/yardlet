import Foundation
import YardletRemote

struct RemoteConversationRest {
    struct Sight: Equatable {
        var isSeen: Bool
        var followsSelection: Bool
    }

    static let delay: TimeInterval = 30
    var sights: [UUID: Sight] = [:]
    private(set) var resting: Set<String> = []
    private var unwatchedSince: [String: Date] = [:]

    func isSeen(_ viewer: UUID, covered: Set<UUID>) -> Bool {
        sights[viewer]?.isSeen != false && !covered.contains(viewer)
    }

    func isSelectionSeen(covered: Set<UUID>) -> Bool {
        let followers = sights.filter(\.value.followsSelection).keys
        return followers.isEmpty || followers.contains { isSeen($0, covered: covered) }
    }

    mutating func review(_ kept: [String], watched: Set<String>, now: Date) -> (due: [String], wait: TimeInterval?) {
        var due: [String] = [], wait: TimeInterval?
        unwatchedSince = unwatchedSince.filter { kept.contains($0.key) && !watched.contains($0.key) }
        for taskID in kept where !watched.contains(taskID) && !resting.contains(taskID) {
            let since = unwatchedSince[taskID] ?? now
            unwatchedSince[taskID] = since
            let left = Self.delay - now.timeIntervalSince(since)
            if left <= 0 { due.append(taskID) } else { wait = min(wait ?? left, left) }
        }
        return (due, wait)
    }

    mutating func rest(_ taskID: String) {
        resting.insert(taskID)
        unwatchedSince[taskID] = nil
    }

    @discardableResult
    mutating func wake(_ taskID: String) -> Bool { resting.remove(taskID) != nil }
}

extension RemoteHostModel {
    func setSight(_ isSeen: Bool, for viewer: UUID, followsSelection: Bool = true) {
        let sight = RemoteConversationRest.Sight(isSeen: isSeen, followsSelection: followsSelection)
        guard rest.sights[viewer] != sight else { return }
        rest.sights[viewer] = sight
        reviewFollowedTask()
        reviewConversations()
    }

    func reviewConversations(now: Date = SteadyTime.now) {
        let watched = watchedTasks
        for taskID in subscribed where watched.contains(taskID) && rest.resting.contains(taskID) {
            takeAgain(taskID)
            Task { await readTaskRail(taskID) }
        }
        let (due, wait) = rest.review(subscribed, watched: watched, now: now)
        for taskID in due { letGo(taskID) }
        restTimer?.cancel()
        restTimer = wait.map { wait in
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(max(wait, 0.05)))
                guard !Task.isCancelled else { return }
                self?.reviewConversations()
            }
        }
    }
}
