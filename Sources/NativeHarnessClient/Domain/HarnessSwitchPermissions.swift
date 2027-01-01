import Foundation

enum HarnessSwitchPermissions {
    static let readOnlyStage = "readOnly"

    static func stage(harness: HarnessKind, options: [String: String]) -> String? {
        if TaskPermissionLevel.level(harness: harness, options: options) == .readOnly { return readOnlyStage }
        return PermissionStage.stage(harness: harness, options: options).map { String($0.rawValue) }
    }

    static func carried(from harness: HarnessKind, options: [String: String], to target: HarnessKind) -> [String: String] {
        switch stage(harness: harness, options: options) {
        case readOnlyStage: readOnlyOptions(for: target)
        case let value?: Int(value).flatMap(PermissionStage.init(rawValue:))?.options(for: target) ?? [:]
        case nil: [:]
        }
    }

    static func readOnlyOptions(for harness: HarnessKind) -> [String: String] {
        switch harness {
        case .claudeCode: [ClaudeLaunchOption.permissionMode: ClaudePermissionMode.plan]
        case .codex: [CodexRunLocation.storageKey: CodexRunLocation.readOnly.rawValue]
        case .antigravityCLI: [AntigravityPermissionMode.optionID: AntigravityPermissionMode.plan]
        default: [:]
        }
    }

    static func options(
        leaving source: TaskSessionEntry?, harness: HarnessKind, current options: [String: String],
        to target: HarnessKind, returningTo entry: TaskSessionEntry?
    ) -> [String: String]? {
        let carried = carried(from: harness, options: options, to: target)
        guard let entry else { return carried }
        let changedWhileAway = source?.carriedStage != nil && source?.carriedStage != stage(harness: harness, options: options)
        guard changedWhileAway else { return nil }
        var kept = entry.providerOptions
        for key in permissionKeys(of: target) { kept.removeValue(forKey: key) }
        return kept.merging(carried) { _, new in new }
    }

    static func permissionKeys(of harness: HarnessKind) -> [String] {
        switch harness {
        case .claudeCode: [ClaudeLaunchOption.permissionMode]
        case .codex: [CodexRunLocation.storageKey]
        case .antigravityCLI: [AntigravityPermissionMode.optionID]
        case .museCode: [MuseApprovalMode.optionID]
        default: []
        }
    }
}
