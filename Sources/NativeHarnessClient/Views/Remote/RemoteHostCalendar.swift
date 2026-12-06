import SwiftUI
import YardletRemote

extension RemoteHostView {
    var showsCalendar: Bool { shell.section == .calendar && model.calendar.isEnabled && !model.showsSchedules }

    func selectSection(_ section: ShellSection) {
        withAnimation(ParityMotion.easeInOut(reduceMotion: reduceMotion)) {
            model.showsSchedules = false
            model.showsArchive = false
            shell.isSidebarVisible = true
            shell.section = section
        }
        if section == .calendar, model.offersSchedules { model.schedules.load() }
        if section == .mail { model.mailbox.noteShown() }
    }

    @ViewBuilder var calendarDetail: some View {
        if model.needsMailCalendarPermission {
            VStack(spacing: 0) {
                if titleBarContext.tabs == nil {
                    RemoteTitleBar(context: titleBarContext) { WindowDragRegion().frame(maxWidth: .infinity) }
                }
                RemoteConnectionBanner(model: model, directory: directory)
                RemotePermissionNote(text: permissionWords)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            CalendarWorkspace(
                center: model.calendar, window: shell.calendarWindow, schedules: model.schedules.definitions,
                titleBar: { accessory in
                    AnyView(VStack(spacing: 0) {
                        RemoteTitleBar(context: titleBarContext) { accessory }
                        RemoteConnectionBanner(model: model, directory: directory)
                    })
                },
                onOpenSchedule: openHostSchedule,
                onSelectEvent: showEvent,
                onOpenConnectors: { model.openSettings(section: SettingsSection.connectors.rawValue) },
                onAskAgent: { event, account in
                    askAgent(CalendarText.handoff(event, account: account, calendar: shell.calendarWindow.calendar))
                })
        }
    }

    func openHostSchedule(_ id: UUID) {
        shell.section = .tasks
        model.showsArchive = false
        model.showsSchedules = true
        model.schedules.load()
        model.select(.schedule(id.uuidString))
    }

    func showEvent(_ event: CalendarEvent) {
        let window = shell.calendarWindow
        if !window.range.contains(event.start) { window.show(event.start, as: window.span) }
        window.selection = event.id
        selectSection(.calendar)
    }

    func askAgent(_ reference: String) {
        drafts.newTaskProjectID = RemoteTaskProjection.chatsProjectID
        let draft = drafts.newTask
        if !draft.text.contains(reference) {
            let kept = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
            draft.text = kept.isEmpty ? reference : kept + "\n\n" + reference
        }
        showHome()
    }

    var permissionWords: String {
        RemoteHostModel.message(for: RemoteError(.notAllowed, reason: .mailCalendar), host: model.name)
    }
}

struct RemotePermissionNote: View {
    let text: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "lock")
                .font(.system(size: 20, weight: .regular))
                .foregroundStyle(.tertiary)
            Text(text)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: 360)
        .accessibilityElement(children: .combine)
    }
}
