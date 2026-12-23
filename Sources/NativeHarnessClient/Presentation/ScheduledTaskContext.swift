import Foundation

struct ScheduledTaskContext {
    var task: (UUID) -> SessionRecord? = { _ in nil }
    var projectName: (ScheduledTask) -> String = { _ in "" }
    var accountName: (ScheduledTask) -> String? = { _ in nil }
    var usage: (ScheduledTask) -> TokenUsageAmount? = { _ in nil }
    var browserProfileName: (ScheduledTask) -> String? = { _ in nil }
}

