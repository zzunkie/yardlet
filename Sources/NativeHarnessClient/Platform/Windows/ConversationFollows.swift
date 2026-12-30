import Foundation

@MainActor
final class ConversationFollows {
    struct State: Equatable {
        var isAttached: Bool
        var folder: URL
        var connection: ProviderConnection?
        var program: URL?
    }

    private struct Follow {
        var places: Set<ObjectIdentifier>
        let state: State
        let work: [Task<Void, Never>]

        func stop() {
            for task in work { task.cancel() }
        }
    }

    private var follows: [SessionRecord.ID: Follow] = [:]
    private let start: @MainActor (SessionRecord.ID) -> [Task<Void, Never>]

    init(start: @escaping @MainActor (SessionRecord.ID) -> [Task<Void, Never>]) {
        self.start = start
    }

    func holds(_ id: SessionRecord.ID) -> Bool { follows[id] != nil }

    func enter(_ id: SessionRecord.ID, _ state: State, from place: AnyObject) {
        var places: Set = [ObjectIdentifier(place)]
        if let follow = follows[id] {
            places.formUnion(follow.places)
            if follow.state == state {
                follows[id]?.places = places
                return
            }
            follow.stop()
        }
        follows[id] = Follow(places: places, state: state, work: start(id))
    }

    func leave(_ id: SessionRecord.ID, from place: AnyObject) {
        guard follows[id]?.places.remove(ObjectIdentifier(place)) != nil, follows[id]?.places.isEmpty == true else { return }
        follows.removeValue(forKey: id)?.stop()
    }
}
