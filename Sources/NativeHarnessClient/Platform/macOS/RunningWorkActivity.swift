import AppKit
import Foundation
import IOKit
import Observation
import YardletLidSleep

@MainActor final class RunningWorkActivity {
    private var token: NSObjectProtocol?
    private var displayToken: NSObjectProtocol?
    private weak var followed: AppModel?
    private var working = false
    private var observers: [NSObjectProtocol] = []
    private var powerCheck: Timer?
    private let defaults: UserDefaults
    private let conditions: @MainActor () -> PowerConditions
    var lidHelper: LidSleepHelper? {
        didSet {
            lidHelper?.keepingAwakeChanged = { [weak self] in self?.showLidState() }
            lidHelper?.statusChanged = { [weak self] in self?.refresh() }
        }
    }
    private let lidIsClosed: @MainActor () -> Bool
    private var lidPreferenceWasOn: Bool?
    private var initialLidPreference: Bool?
    private var lidChangedBeforeLoad = false
    private var toldHot = false
    var notify: (@MainActor (String, String, String) -> Void)?

    init(defaults: UserDefaults = .yardlet,
         conditions: @escaping @MainActor () -> PowerConditions = { PowerSourceWatch.shared.current() },
         lidHelper: LidSleepHelper? = nil,
         lidIsClosed: @escaping @MainActor () -> Bool = Clamshell.isClosed) {
        self.defaults = defaults
        self.conditions = conditions
        self.lidIsClosed = lidIsClosed
        self.lidHelper = lidHelper
        lidHelper?.keepingAwakeChanged = { [weak self] in self?.showLidState() }
        lidHelper?.statusChanged = { [weak self] in self?.refresh() }
    }

    var isHolding: Bool { token != nil }
    var isHoldingDisplay: Bool { displayToken != nil }
    private(set) var isPausedForBattery = false
    private(set) var lidPause: LidAwakePause?

    func follow(_ model: AppModel) {
        guard followed !== model else { return }
        followed = model
        PowerSourceWatch.shared.onChange { [weak self] in self?.refresh() }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: UserDefaults.didChangeNotification, object: defaults, queue: nil) { [weak self] _ in
                guard let self else { return }
                Task { @MainActor in self.refresh() }
            },
            center.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            },
            center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.lidHelper?.refreshStatus()
                    self?.refresh()
                }
            }
        ]
        track()
    }

    func update(isWorking: Bool) {
        working = isWorking
        if isWorking, token == nil {
            token = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled],
                reason: "A Yardlet task is running")
        } else if !isWorking, let token {
            ProcessInfo.processInfo.endActivity(token)
            self.token = nil
        }
        refresh()
    }

    func refresh() {
        let conditions = conditions()
        let allowed = conditions.allowsKeepingAwake
        let wanted = working && KeepScreenAwakePreference.isOn(in: defaults)
        let holds = wanted && allowed
        let paused = wanted && !allowed
        let lidWanted = refreshLidHelper()
        let lidPause: LidAwakePause? = !lidWanted ? nil
            : conditions.isCriticallyHot ? .heat
            : !allowed ? .battery
            : nil
        lidHelper?.keepAwake(lidWanted && lidPause == nil)
        if let lidPause, lidPause != self.lidPause {
            switch lidPause {
            case .battery:
                post(L10n.string("Closing the lid puts the Mac to sleep now"),
                     L10n.string("The battery is under 20%. Yardlet keeps tasks working with the lid closed again on power."),
                     "yardlet.lidAwakePausedForBattery")
            case .heat:
                post(L10n.string("The Mac is too hot, so closing the lid puts it to sleep"),
                     L10n.string("Yardlet keeps tasks working with the lid closed again once the Mac cools down."),
                     "yardlet.lidAwakePausedForHeat")
                toldHot = true
            }
        }
        if paused, !isPausedForBattery, !(lidPause == .battery && self.lidPause != .battery) {
            post(L10n.string("The screen can lock now"),
                 L10n.string("The battery is under 20%. Yardlet keeps the screen unlocked again on power."),
                 "yardlet.screenAwakePausedForBattery")
        }
        isPausedForBattery = paused
        self.lidPause = lidPause
        followed?.screenAwakePausedForBattery = paused
        followed?.lidAwakePause = lidPause
        if holds, displayToken == nil {
            displayToken = ProcessInfo.processInfo.beginActivity(options: [.idleDisplaySleepDisabled],
                reason: "A Yardlet task is running and the screen stays unlocked")
        } else if !holds, let displayToken {
            ProcessInfo.processInfo.endActivity(displayToken)
            self.displayToken = nil
        }
        followed?.keepsScreenAwake = displayToken != nil
        showLidState()
        if wanted || lidWanted, powerCheck == nil {
            powerCheck = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.checkAgain() }
            }
        } else if !wanted, !lidWanted {
            powerCheck?.invalidate()
            powerCheck = nil
        }
    }

    private func showLidState() {
        let keepsLidAwake = lidHelper?.isKeepingAwake == true
        followed?.keepsAwakeWithLidClosed = keepsLidAwake
        let hot = conditions().thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
        if keepsLidAwake, hot, !toldHot, lidIsClosed() {
            toldHot = true
            post(L10n.string("The Mac is hot with its lid closed"),
                 L10n.string("Tasks keep working. Open the lid or move the Mac somewhere cooler."),
                 "yardlet.lidAwakeHot")
        } else if !hot {
            toldHot = false
        }
    }

    func checkAgain() {
        if lidHelper?.status == .needsApproval { lidHelper?.refreshStatus() }
        lidHelper?.renew()
        refresh()
    }

    private func refreshLidHelper() -> Bool {
        guard let lidHelper else { return false }
        let isOn = LidClosedWorkPreference.isOn(in: defaults)
        if !lidHelper.hasLoadedStatus {
            if let initial = initialLidPreference {
                if isOn != initial { lidChangedBeforeLoad = true }
            } else {
                initialLidPreference = isOn
            }
            return false
        }
        if isOn != lidPreferenceWasOn {
            let firstRead = lidPreferenceWasOn == nil
            let toggledBeforeLoad = firstRead && lidChangedBeforeLoad
            lidPreferenceWasOn = isOn
            if isOn {
                lidHelper.turnOn(opensSettings: !firstRead || toggledBeforeLoad)
            } else if !firstRead || lidHelper.status == .ready || lidHelper.status == .needsApproval {
                lidHelper.turnOff()
            }
        }
        return working && isOn && lidHelper.status == .ready
    }

    private func post(_ title: String, _ body: String, _ identifier: String) {
        if let notify { return notify(title, body, identifier) }
        guard let model = followed else { return }
        Task { await model.systemNotificationCenter.post(title: title, body: body, identifier: identifier) }
    }

    private func track() {
        guard let model = followed else { return }
        let working = withObservationTracking { model.keepsMacAwake } onChange: { [weak self] in
            Task { @MainActor in self?.track() }
        }
        update(isWorking: working)
    }
}

enum Clamshell {
    @MainActor static func isClosed() -> Bool { state() as? Bool ?? false }

    @MainActor static func hasLid() -> Bool { state() != nil }

    @MainActor private static func state() -> CFTypeRef? {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return nil }
        defer { IOObjectRelease(root) }
        return IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue()
    }
}
