import Foundation

@MainActor
final class RemoteSnapshotPreferences {
    private struct Values: Equatable {
        var antigravitySteers: Bool
        var followUp: FollowUpMode

        init(_ defaults: UserDefaults) {
            antigravitySteers = AntigravityLiveSteer.isEnabled(in: defaults)
            followUp = FollowUpMode.current(in: defaults)
        }
    }

    private var values: Values
    var antigravitySteers: Bool { values.antigravitySteers }
    var onChange: (() -> Void)?
    nonisolated(unsafe) private let observers: [NSObjectProtocol]
    private var refresh: Task<Void, Never>?

    init(defaults: UserDefaults) {
        nonisolated(unsafe) let watched = defaults
        let (changes, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: UserDefaults.didChangeNotification, object: defaults, queue: nil) { _ in
                signal.yield(())
            },
            center.addObserver(forName: AntigravityLiveSteer.didChangeNotification, object: nil, queue: nil) { _ in
                signal.yield(())
            }
        ]
        values = Values(defaults)
        refresh = Task.detached(priority: .utility) { [weak self] in
            for await _ in changes {
                await self?.update(Values(watched))
            }
        }
    }

    deinit {
        refresh?.cancel()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    private func update(_ latest: Values) {
        guard values != latest else { return }
        values = latest
        onChange?()
    }
}
