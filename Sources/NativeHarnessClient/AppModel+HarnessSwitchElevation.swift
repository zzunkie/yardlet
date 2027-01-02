import Foundation

extension HarnessSwitchPermissions {
    static func runsWithoutAsking(_ harness: HarnessKind, options: [String: String]) -> Bool {
        TaskPermissionLevel.level(harness: harness, options: options) == .elevated
            || PermissionStage.stage(harness: harness, options: options) == .neverAsks
            || (harness == .codex && CodexRunLocation.restored(from: options).isElevated)
    }

    static func mayRunWithoutAsking(leaving origin: TaskSessionEntry, to target: HarnessKind,
                                    returningTo entry: TaskSessionEntry?) -> Bool {
        let started = options(leaving: origin, harness: origin.harness, current: origin.providerOptions, to: target,
                              returningTo: nil) ?? [:]
        if runsWithoutAsking(target, options: started) { return true }
        guard let entry else { return false }
        let returned = options(leaving: origin, harness: origin.harness, current: origin.providerOptions, to: target,
                               returningTo: entry) ?? entry.providerOptions
        return runsWithoutAsking(target, options: returned)
    }
}

extension AppModel {
    func checkHarnessSwitch(to harness: HarnessKind, in id: UUID, for permit: HarnessSwitchPermit?) async throws {
        guard let permit else { return }
        let grant = await permit.read()
        guard let record = store.session(id) else { return }
        try grant.check(elevates: harnessSwitchRunsWithoutAsking(harness, in: record))
    }

    func harnessSwitchRunsWithoutAsking(_ harness: HarnessKind, in record: SessionRecord) -> Bool {
        if let chain = record.sessionChain, let pending = chain.pending, pending.phase == .prepared,
           let origin = chain.entry(pending.originEntryID), origin.harness == harness {
            return harnessSwitchGoesBackToFullAccess(record)
        }
        let base = Self.withoutPreparedSwitch(record)
        guard base.harness != harness, let target = harnessSwitchTarget(harness, for: record) else { return false }
        let chain = base.sessionChain ?? .starting(from: base, device: TaskSessionChain.thisDevice, at: Date())
        guard let origin = chain.activeEntry else { return false }
        return HarnessSwitchPermissions.mayRunWithoutAsking(
            leaving: origin, to: harness, returningTo: chain.returnEntry(for: target, device: TaskSessionChain.thisDevice))
    }

    func harnessSwitchGoesBackToFullAccess(_ record: SessionRecord) -> Bool {
        guard let chain = record.sessionChain, let pending = chain.pending,
              let origin = chain.entry(pending.originEntryID) else { return false }
        return HarnessSwitchPermissions.runsWithoutAsking(origin.harness, options: origin.providerOptions)
            && !HarnessSwitchPermissions.runsWithoutAsking(record.harness, options: record.providerOptions)
    }
}
