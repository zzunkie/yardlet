import Foundation

enum PermissionStage: Int, CaseIterable, Comparable, Sendable {
    case asks
    case editsAllowed
    case asksWhenRisky
    case neverAsks

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    func options(for harness: HarnessKind) -> [String: String] {
        guard let table = Self.table(for: harness), let stage = offered(by: harness),
              let value = table.values[stage] else { return [:] }
        return [table.key: value]
    }

    func offered(by harness: HarnessKind) -> Self? {
        if Self.hasNoApprovals(harness) { return .neverAsks }
        guard let table = Self.table(for: harness) else { return nil }
        return Self.allCases.last { $0 <= self && table.values[$0] != nil }
    }

    static func stage(harness: HarnessKind, options: [String: String]) -> Self? {
        if hasNoApprovals(harness) { return .neverAsks }
        switch harness {
        case .claudeCode:
            let mode = options[ClaudeLaunchOption.permissionMode]
            if mode == nil || mode == "default" { return .asks }
        case .codex:
            return switch CodexRunLocation.restored(from: options) {
            case .askForApproval: .asks
            case .approveForMe: .asksWhenRisky
            case .dangerFullAccess: .neverAsks
            case .custom, .readOnly: nil
            }
        case .antigravityCLI:
            guard let mode = AntigravityPermissionMode.saved(in: options) else { return .asks }
            return table(for: harness)?.stage(of: mode)
        case .museCode:
            let mode = options[MuseApprovalMode.optionID]
            if mode == nil || mode == MuseApprovalMode.promptUnmatched { return .asks }
        default:
            return nil
        }
        guard let table = table(for: harness), let value = options[table.key] else { return nil }
        return table.stage(of: value)
    }

    static func hasNoApprovals(_ harness: HarnessKind) -> Bool {
        harness == .cursorAgent || harness == .pi
    }

    private struct Table {
        let key: String
        let values: [PermissionStage: String]

        func stage(of value: String) -> PermissionStage? {
            values.first { $0.value == value }?.key
        }
    }

    private static func table(for harness: HarnessKind) -> Table? {
        switch harness {
        case .claudeCode:
            Table(key: ClaudeLaunchOption.permissionMode, values: [
                .asks: ClaudePermissionMode.manual, .editsAllowed: ClaudePermissionMode.acceptEdits,
                .asksWhenRisky: ClaudePermissionMode.auto, .neverAsks: ClaudePermissionMode.bypassPermissions
            ])
        case .codex:
            Table(key: CodexRunLocation.storageKey, values: [
                .asks: CodexRunLocation.askForApproval.rawValue, .asksWhenRisky: CodexRunLocation.approveForMe.rawValue,
                .neverAsks: CodexRunLocation.dangerFullAccess.rawValue
            ])
        case .antigravityCLI:
            Table(key: AntigravityPermissionMode.optionID, values: [
                .asks: AntigravityPermissionMode.standard, .editsAllowed: AntigravityPermissionMode.acceptEdits,
                .asksWhenRisky: AntigravityPermissionMode.auto, .neverAsks: AntigravityPermissionMode.bypass
            ])
        case .museCode:
            Table(key: MuseApprovalMode.optionID, values: [
                .asks: MuseApprovalMode.onRequest, .neverAsks: MuseApprovalMode.allowAll
            ])
        default:
            nil
        }
    }
}
