import Foundation
import Observation

/// The devices the person let each task's agent use. An approval holds only for the task it was given in, and only
/// while Yardlet runs, as each task attaches its own devices and copies (`SimulatorCenter`): kept for every task, a
/// later task, a scheduled run's or one that asks nothing, would reach a device another task was allowed. Who is asked
/// is the tools' rule (`SimulatorAgentTools`). The Simulator tab's device menu takes an approval back, and turning the
/// Simulator switch off takes them all.
@MainActor @Observable
final class SimulatorApprovals {
    /// Where approvals were once kept for every task, which a launch removes (`PreferenceKeyCarryOver.retiredKeys`).
    static let retiredKey = "YardletSimulatorApprovedDevices"

    private var perTask: [UUID: Set<SimulatorDeviceIdentity>] = [:]

    func isApproved(_ device: SimulatorDeviceIdentity, for task: UUID) -> Bool {
        perTask[task]?.contains(device) == true
    }

    func approve(_ device: SimulatorDeviceIdentity, for task: UUID) {
        perTask[task, default: []].insert(device)
    }

    /// The person takes the approval back, in every task: the next tool on the device asks again.
    func revoke(_ device: SimulatorDeviceIdentity) {
        for task in Array(perTask.keys) {
            perTask[task]?.remove(device)
            if perTask[task]?.isEmpty == true { perTask[task] = nil }
        }
    }

    /// Whether the person let any task use the device.
    func isApprovedAnywhere(_ device: SimulatorDeviceIdentity) -> Bool {
        perTask.values.contains { $0.contains(device) }
    }

    /// The Simulator switch turned off: every approval goes.
    func removeAll() {
        perTask = [:]
    }

    func taskRemoved(_ task: UUID) {
        perTask[task] = nil
    }
}
