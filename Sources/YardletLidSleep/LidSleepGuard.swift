import Foundation

public protocol SleepDisabledSetting: AnyObject {
    var isOn: Bool { get }
    func set(_ on: Bool) -> Bool
}

public protocol SleepDisabledRecord: AnyObject {
    var exists: Bool { get }
    func write() -> Bool
    func remove()
}

public final class LidSleepGuard {
    public typealias Client = Int

    public static let lease: TimeInterval = 10 * 60

    private let setting: SleepDisabledSetting
    private let record: SleepDisabledRecord
    private let conditions: () -> PowerConditions
    private let now: () -> Date
    private var keepingAwake: [Client: Date] = [:]

    public private(set) var isHolding = false

    public init(setting: SleepDisabledSetting, record: SleepDisabledRecord,
                conditions: @escaping () -> PowerConditions, now: @escaping () -> Date = Date.init) {
        self.setting = setting
        self.record = record
        self.conditions = conditions
        self.now = now
    }

    public func start() { reconcile() }

    @discardableResult
    public func set(_ client: Client, keepsAwake: Bool) -> Bool {
        keepingAwake[client] = keepsAwake ? now() : nil
        reconcile()
        return isHolding
    }

    public func disconnect(_ client: Client) {
        keepingAwake[client] = nil
        reconcile()
    }

    public func powerChanged() { reconcile() }

    public func stop() {
        keepingAwake.removeAll()
        reconcile()
    }

    public var wantsPowerChecks: Bool { !keepingAwake.isEmpty }

    public var isIdle: Bool { keepingAwake.isEmpty && !record.exists }

    private func reconcile() {
        let now = now()
        keepingAwake = keepingAwake.filter { now.timeIntervalSince($0.value) < Self.lease }
        if !keepingAwake.isEmpty, conditions().allowsKeepingLidClosedAwake {
            if setting.isOn {
                isHolding = true
                return
            }
            guard record.write() else {
                isHolding = false
                return
            }
            isHolding = setting.set(true)
            if !isHolding { record.remove() }
            return
        }
        isHolding = false
        guard record.exists else { return }
        if setting.isOn { _ = setting.set(false) }
        if !setting.isOn { record.remove() }
    }
}
