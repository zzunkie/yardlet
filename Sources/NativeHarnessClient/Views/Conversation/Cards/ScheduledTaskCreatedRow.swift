import SwiftUI

struct ScheduledTaskRowActions {
    var schedule: @MainActor (UUID) -> ScheduledTask?
    var nextRun: @MainActor (ScheduledTask) -> Date?
    var isStarting: @MainActor (UUID) -> Bool = { _ in false }
    var now: @MainActor () -> Date = Date.init
    var open: @MainActor (UUID) -> Void
}

private struct ScheduledTaskRowActionsKey: EnvironmentKey {
    static let defaultValue: ScheduledTaskRowActions? = nil
}

extension EnvironmentValues {
    var scheduledTaskRowActions: ScheduledTaskRowActions? {
        get { self[ScheduledTaskRowActionsKey.self] }
        set { self[ScheduledTaskRowActionsKey.self] = newValue }
    }
}

struct ScheduledTaskCreatedRow: View {
    let creation: ConversationScheduleCreation

    static let maximumWidth: CGFloat = 480

    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.scheduledTaskRowActions) private var actions

    var body: some View {
        let schedule = actions?.schedule(creation.scheduleID)
        let name = schedule?.name ?? creation.name
        let detail = detail(schedule)
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "clock")
                .font(.system(size: 13 * interfaceScale))
                .foregroundStyle(ConversationDesign.secondary)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.system(size: 13 * interfaceScale, weight: .medium))
                    .foregroundStyle(schedule == nil && actions != nil ? ConversationDesign.secondary : ConversationDesign.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(detail)
                    .font(.system(size: 12 * interfaceScale))
                    .foregroundStyle(ConversationDesign.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let actions, schedule != nil {
                Button(L10n.string("Open")) { actions.open(creation.scheduleID) }
                    .parityLinkButton()
                    .font(.system(size: 12 * interfaceScale))
                    .parityPointer()
                    .help(L10n.format("Open %@ in Scheduled tasks", name))
                    .accessibilityLabel(L10n.format("Open %@ in Scheduled tasks", name))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: Self.maximumWidth, alignment: .leading)
        .overlay {
            RoundedRectangle(cornerRadius: ParityTheme.panelCornerRadius).stroke(ParityTheme.strongSeparator)
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.format("Scheduled task %@", name))
    }

    private func detail(_ schedule: ScheduledTask?) -> String {
        guard let actions else { return L10n.string("Scheduled task") }
        guard let schedule else { return L10n.string("Deleted") }
        let now = actions.now()
        let status = ScheduleText.status(schedule, nextRun: actions.nextRun(schedule),
                                         isStarting: actions.isStarting(schedule.id), now: now)
        if case .once = schedule.trigger { return L10n.string("Once") + " · " + status }
        return ScheduleText.summary(schedule.trigger, now: now) + " · " + status
    }
}
