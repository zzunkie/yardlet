import Foundation
import Observation

@MainActor @Observable
final class SimulatorApprovals {
    static let retiredKey = "YardletSimulatorApprovedDevices"

    private var perTask: [UUID: Set<SimulatorDeviceIdentity>] = [:]

    func isApproved(_ device: SimulatorDeviceIdentity, for task: UUID) -> Bool {
        perTask[task]?.contains(device) == true
    }

    func approve(_ device: SimulatorDeviceIdentity, for task: UUID) {
        perTask[task, default: []].insert(device)
    }

    func revoke(_ device: SimulatorDeviceIdentity) {
        for task in Array(perTask.keys) {
            perTask[task]?.remove(device)
            if perTask[task]?.isEmpty == true { perTask[task] = nil }
        }
    }

    func isApprovedAnywhere(_ device: SimulatorDeviceIdentity) -> Bool {
        perTask.values.contains { $0.contains(device) }
    }

    func removeAll() {
        perTask = [:]
    }

    func taskRemoved(_ task: UUID) {
        perTask[task] = nil
    }
}
