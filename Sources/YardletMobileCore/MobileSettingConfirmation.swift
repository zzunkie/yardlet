import Foundation
import YardletRemote

public enum MobileSettingConfirmation {
    public static let newTaskRoles: Set<String> = ["mode", "permission", "model", "effort"]

    public static func newTaskSettings(_ settings: [RemoteSetting]) -> [RemoteSetting] {
        settings.filter { setting in
            !setting.choices.isEmpty && (setting.role.map(newTaskRoles.contains) ?? true)
        }
    }

    public static func asked(picking value: String, in setting: RemoteSetting) -> RemoteSetting.Confirmation? {
        guard value != setting.value else { return nil }
        return confirmation(of: value, in: setting)
    }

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

    public static func isConfirmed(_ settings: [RemoteSetting], values: [String: String],
                                   confirmed: [String: String]) -> Bool {
        let asking = settings.filter { confirmation(of: values[$0.id] ?? $0.value, in: $0) != nil }
        return !asking.isEmpty && asking.allSatisfy { confirmed[$0.id] == (values[$0.id] ?? $0.value) }
    }

    private static func confirmation(of value: String, in setting: RemoteSetting) -> RemoteSetting.Confirmation? {
        setting.choices.first { $0.value == value }?.confirm
    }
}
