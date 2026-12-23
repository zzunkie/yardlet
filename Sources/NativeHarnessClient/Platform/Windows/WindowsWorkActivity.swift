import Foundation
import Observation

@MainActor
final class WindowsWorkActivity {
    typealias Hold = @MainActor (_ need: WindowsPower.Need, _ reason: String) -> (() -> Void)?

    static let checkInterval: Duration = .seconds(60)
    private let defaults: UserDefaults
    private let battery: @MainActor () -> WindowsPower.Battery
    private let hold: Hold
    private let notify: (@MainActor (String, String, String) -> Void)?
    private weak var followed: AppModel?
    private var working = false
    private var awake: (() -> Void)?
    private var screen: (() -> Void)?
    private var preferenceObserver: NSObjectProtocol?
    private var check: Task<Void, Never>?
    private(set) var isPausedForBattery = false

    init(defaults: UserDefaults = .yardlet,
         battery: @escaping @MainActor () -> WindowsPower.Battery = { WindowsPower.battery() },
         hold: @escaping Hold = { WindowsPower.hold($0, reason: $1) },
         notify: (@MainActor (String, String, String) -> Void)? = nil) {
        self.defaults = defaults
        self.battery = battery
        self.hold = hold
        self.notify = notify
    }

    var isHolding: Bool { awake != nil }
    var isHoldingScreen: Bool { screen != nil }

    func follow(_ model: AppModel) {
        guard followed !== model else { return }
        followed = model
        preferenceObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: defaults, queue: nil
        ) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        track()
    }

    func update(isWorking: Bool) {
        working = isWorking
        if isWorking, awake == nil {
            awake = hold(.system, L10n.string("A Yardlet task is running"))
        } else if !isWorking {
            awake?()
            awake = nil
        }
        refresh()
    }

    func refresh() {
        let wanted = working && KeepScreenAwakePreference.isOn(in: defaults)
        let holds = wanted && battery().allowsScreenOn
        let paused = wanted && !holds
        if holds, screen == nil {
            screen = hold(.display, L10n.string("A Yardlet task is running"))
        } else if !holds {
            screen?()
            screen = nil
        }
        if paused, !isPausedForBattery {
            post(L10n.string("The screen can lock now"),
                 L10n.string("The battery is under 20%. Yardlet keeps the screen unlocked again on power."),
                 "yardlet.screenAwakePausedForBattery")
        }
        isPausedForBattery = paused
        followed?.screenAwakePausedForBattery = paused
        followed?.keepsScreenAwake = screen != nil
        if !wanted {
            check?.cancel()
            check = nil
        } else if check == nil {
            check = Task { [weak self] in
                while (try? await Task.sleep(for: Self.checkInterval)) != nil { self?.refresh() }
            }
        }
    }

    private func post(_ title: String, _ body: String, _ identifier: String) {
        if let notify { return notify(title, body, identifier) }
        guard let model = followed else { return }
        Task { await model.systemNotificationCenter.post(title: title, body: body, identifier: identifier) }
    }

    private func track() {
        guard let model = followed else { return }
        let isWorking = withObservationTracking { model.keepsMacAwake } onChange: { [weak self] in
            Task { @MainActor in self?.track() }
        }
        update(isWorking: isWorking)
    }
}
