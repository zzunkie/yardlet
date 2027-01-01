import AppKit
import SwiftUI

struct ScheduledTaskDetail: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let schedule: ScheduledTask
    let nextRun: Date?
    let isStarting: Bool
    let now: Date
    let context: ScheduledTaskContext
    let actions: ScheduledTaskActions
    var calendar: Calendar = .autoupdatingCurrent

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                if let notice { noticeView(notice) }
                details
                promptCard
                history
            }
            .padding(.horizontal, 32)
            .padding(.vertical, 26)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(ParityTheme.canvas)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(schedule.name)
                    .font(.yardlet(.title2, scale: interfaceScale).weight(.semibold))
                    .lineLimit(2)
                    .textSelection(.enabled)
                Text(verbatim: ScheduledTaskDetailProjection.subtitle(schedule, nextRun: nextRun, isStarting: isStarting,
                                                                      now: now, calendar: calendar))
                    .font(.yardlet(.callout, scale: interfaceScale))
                    .foregroundStyle(.secondaryText)
            }
            Spacer(minLength: 12)
            Button {
                actions.runNow(schedule.id)
            } label: {
                Label(L10n.string("Run now"), systemImage: "play.fill")
            }
            .disabled(isStarting)
            .parityPointer()
            if schedule.isEnabled {
                Button(L10n.string("Pause")) { actions.setEnabled(schedule.id, false) }
                    .parityPointer()
            } else if schedule.canResume {
                Button(L10n.string("Resume")) { actions.setEnabled(schedule.id, true) }
                    .parityPointer()
            }
            Button(L10n.string("Edit…")) { actions.edit(schedule.id) }
                .disabled(!actions.canEdit)
                .parityPointer()
            Menu {
                Button(L10n.string("Delete…"), role: .destructive) { actions.delete(schedule.id) }
                    .disabled(!actions.canEdit)
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel(L10n.string("More"))
        }
    }

    private struct Notice {
        let text: String
        let systemImage: String
        let tint: Color
    }

    private var notice: Notice? {
        guard let notice = ScheduledTaskDetailProjection.notice(for: schedule) else { return nil }
        switch notice.kind {
        case .stopped: return Notice(text: notice.text, systemImage: "exclamationmark.triangle.fill", tint: .warningTint)
        case .imported: return Notice(text: notice.text, systemImage: "square.and.arrow.down", tint: ParityTheme.text2)
        }
    }

    private func noticeView(_ notice: Notice) -> some View {
        Label {
            Text(notice.text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: notice.systemImage).foregroundStyle(notice.tint)
        }
        .font(.yardlet(.callout, scale: interfaceScale))
        .foregroundStyle(.secondaryText)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ParityTheme.subtleFill, in: RoundedRectangle(cornerRadius: 10))
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(detailRows.enumerated()), id: \.offset) { index, row in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(row.0)
                        .foregroundStyle(.secondaryText)
                        .frame(width: 120, alignment: .leading)
                    Text(row.1)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.yardlet(.callout, scale: interfaceScale))
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                if index < detailRows.count - 1 { Divider().padding(.leading, 14) }
            }
        }
        .parityCard(cornerRadius: 10)
    }

    private var detailRows: [(String, String)] {
        ScheduledTaskDetailProjection.rows(for: schedule, context: context, nextRun: nextRun, now: now, calendar: calendar)
            .map { ($0.title, $0.value) }
    }

    private var promptCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.string("Instructions"))
                .font(.yardlet(.caption, scale: interfaceScale).weight(.semibold))
                .foregroundStyle(.secondaryText)
            Text(schedule.prompt)
                .font(.yardlet(.callout, scale: interfaceScale))
                .textSelection(.enabled)
                .lineLimit(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .parityCard(cornerRadius: 10)
        }
    }

    private var history: some View {
        let rows = ScheduledRunRow.rows(for: schedule, task: context.task)
        return VStack(alignment: .leading, spacing: 8) {
            Text(L10n.string("Runs"))
                .font(.yardlet(.caption, scale: interfaceScale).weight(.semibold))
                .foregroundStyle(.secondaryText)
            if rows.isEmpty {
                Text(L10n.string("No runs yet."))
                    .font(.yardlet(.callout, scale: interfaceScale))
                    .foregroundStyle(.secondaryText)
            } else {
                ForEach(ScheduledRunRow.groups(rows, now: now, calendar: calendar), id: \.title) { group in
                    Text(group.title)
                        .font(.yardlet(.caption, scale: interfaceScale))
                        .foregroundStyle(.tertiaryText)
                        .padding(.top, 4)
                        .accessibilityAddTraits(.isHeader)
                    VStack(spacing: 0) {
                        ForEach(group.rows) { row in
                            runRow(row)
                            if row.id != group.rows.last?.id { Divider().padding(.leading, 14) }
                        }
                    }
                    .parityCard(cornerRadius: 10)
                }
            }
        }
    }

    private func runRow(_ row: ScheduledRunRow) -> some View {
        let capHeightSize = NSFont.preferredFont(forTextStyle: .callout).pointSize * interfaceScale
        let content = HStack(alignment: .firstTextBaseline, spacing: 10) {
            Circle()
                .fill(row.isUnread ? ParityTheme.accent : .clear)
                .frame(width: 6, height: 6)
                .centeredOnCapHeight(ofTextSize: capHeightSize)
            Text(ScheduleText.moment(row.at, relativeTo: now, calendar: calendar))
                .font(.yardlet(.callout, scale: interfaceScale).monospacedDigit())
                .frame(width: 150, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.title ?? row.stateText)
                    .font(.yardlet(.callout, scale: interfaceScale))
                    .lineLimit(1)
                Text(row.detailText)
                    .font(.yardlet(.caption, scale: interfaceScale))
                    .foregroundStyle(stateTint(row.state))
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            if row.taskID != nil {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10 * interfaceScale, weight: .semibold))
                    .foregroundStyle(.tertiaryText)
                    .centeredOnCapHeight(ofTextSize: capHeightSize)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        return Group {
            if let taskID = row.taskID {
                Button { actions.openTask(taskID) } label: { content }
                    .buttonStyle(.plain)
                    .parityPointer()
                    .help(L10n.string("Open task"))
            } else {
                content
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func stateTint(_ state: ScheduledRunRow.State) -> Color {
        switch state {
        case .failed, .cutOff, .notStarted: .badTint
        case .waiting: .warningTint
        default: ParityTheme.text2
        }
    }
}

struct ScheduledTaskEmptyDetail: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let hasSchedules: Bool
    let actions: ScheduledTaskActions

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "clock")
                .font(.system(size: 30 * interfaceScale, weight: .light))
                .foregroundStyle(.secondaryText)
            Text(L10n.string(hasSchedules ? "Choose a scheduled task." : "No scheduled tasks."))
                .font(.yardlet(.title3, scale: interfaceScale).weight(.semibold))
            Text(L10n.string("Yardlet starts a scheduled task while it is open. A run missed while it was closed runs once when it opens again."))
                .font(.yardlet(.callout, scale: interfaceScale))
                .foregroundStyle(.secondaryText)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            HStack(spacing: 10) {
                Button(L10n.string("New scheduled task"), action: actions.create)
                    .disabled(!actions.canEdit)
                    .parityProminentButton()
                    .parityPointer()
                Button(L10n.string("Import Schedules from Other Apps…"), action: actions.importFromApps)
                    .disabled(!actions.canImport)
                    .parityPointer()
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ParityTheme.canvas)
    }
}
