import Foundation
import IOKit.ps
import YardletLidSleep

@MainActor final class PowerSourceWatch {
    static let shared = PowerSourceWatch()

    private var latest = PowerConditions()
    private var started = false
    private var listeners: [@MainActor () -> Void] = []
    private var reading = false
    private var readAgain = false

    func current() -> PowerConditions {
        start()
        var conditions = latest
        conditions.thermalState = ProcessInfo.processInfo.thermalState
        return conditions
    }

    func onChange(_ handler: @escaping @MainActor () -> Void) {
        listeners.append(handler)
    }

    private func start() {
        guard !started else { return }
        started = true
        if let source = IOPSNotificationCreateRunLoopSource({ _ in
            MainActor.assumeIsolated { PowerSourceWatch.shared.read() }
        }, nil)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
        read()
    }

    private func read() {
        guard !reading else { readAgain = true; return }
        reading = true
        DispatchQueue.global(qos: .utility).async {
            let reading = PowerConditions.current()
            Task { @MainActor in PowerSourceWatch.shared.store(reading) }
        }
    }

    private func store(_ new: PowerConditions) {
        reading = false
        let changed = new.onBattery != latest.onBattery || new.batteryPercent != latest.batteryPercent
        latest.onBattery = new.onBattery
        latest.batteryPercent = new.batteryPercent
        if readAgain {
            readAgain = false
            read()
        }
        if changed { listeners.forEach { $0() } }
    }
}
