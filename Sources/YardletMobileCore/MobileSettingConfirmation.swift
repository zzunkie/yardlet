import Foundation
import YardletRemote

/// The choices a phone asks about before it sends them (docs/REMOTE_PROTOCOL.md §15.16, §15.23): those the Mac's menu
/// asks to confirm (`confirm`), such as Bypass permissions or Full access, in the Mac's words. A phone sends
/// `confirmed: true` only for what the person accepted on it; the Mac checks again, and refuses one from a device without
/// its Terminal permission (§15.28).
public enum MobileSettingConfirmation {
    /// The roles a phone's new-task form shows: the mode or permission, the model and its effort. The speed (Codex's Fast
    /// mode, which would read only On or Off), the context limit and Plan's indicator stay on the Mac. A Mac without the
    /// composer catalog sends no roles, and its few settings all show.
    public static let newTaskRoles: Set<String> = ["mode", "permission", "model", "effort"]

    /// The settings of `newTaskOptions` a phone's new-task form shows: those with choices, in the roles above.
    public static func newTaskSettings(_ settings: [RemoteSetting]) -> [RemoteSetting] {
        settings.filter { setting in
            !setting.choices.isEmpty && (setting.role.map(newTaskRoles.contains) ?? true)
        }
    }

    /// What picking `value` asks first: its choice's confirmation, unless the setting already has that value.
    public static func asked(picking value: String, in setting: RemoteSetting) -> RemoteSetting.Confirmation? {
        guard value != setting.value else { return nil }
        return confirmation(of: value, in: setting)
    }

    /// The first setting whose value in `values` asks and was not accepted on the phone (`confirmed`, value by setting):
    /// what Start asks about before it sends.
    public static func pending(_ settings: [RemoteSetting], values: [String: String],
                               confirmed: [String: String]) -> (setting: RemoteSetting, value: String,
                                                                confirmation: RemoteSetting.Confirmation)? {
        for setting in settings {
            let value = values[setting.id] ?? setting.value
            if let confirmation = confirmation(of: value, in: setting), confirmed[setting.id] != value {
                return (setting, value, confirmation)
            }
        }
        return nil
    }

    /// `confirmed` for a request: some value asks, and the person accepted each one that does.
    public static func isConfirmed(_ settings: [RemoteSetting], values: [String: String],
                                   confirmed: [String: String]) -> Bool {
        let asking = settings.filter { confirmation(of: values[$0.id] ?? $0.value, in: $0) != nil }
        return !asking.isEmpty && asking.allSatisfy { confirmed[$0.id] == (values[$0.id] ?? $0.value) }
    }

    private static func confirmation(of value: String, in setting: RemoteSetting) -> RemoteSetting.Confirmation? {
        setting.choices.first { $0.value == value }?.confirm
    }
}
