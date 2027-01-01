import SwiftUI

struct CalendarListRail: View {
    let center: CalendarCenter
    let window: CalendarWindowState
    let schedules: [ScheduledTask]
    var schedulesCalendar: Calendar? = nil
    let onSelectEvent: (CalendarEvent) -> Void
    let onOpenConnectors: () -> Void
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: SidebarMetrics.rowSpacing) {
                if center.accounts.isEmpty {
                    noAccounts
                } else {
                    heading(L10n.string("Upcoming"))
                    upcoming
                    heading(L10n.string("Calendars")).padding(.top, 14)
                    calendarList
                }
                heading("Yardlet").padding(.top, center.accounts.isEmpty ? 0 : 8)
                CalendarToggleRow(title: L10n.string("Scheduled runs"), color: ParityTheme.text2, isOn: center.showsSchedules,
                                  showsClock: true) { center.setShowsSchedules(!center.showsSchedules) }
            }
            .padding(.horizontal, SidebarMetrics.rowInset + 2)
            .padding(.top, 10)
            .padding(.bottom, 12)
        }
        .innerRailSurface()
    }

    @ViewBuilder
    private var upcoming: some View {
        let days = CalendarUpcomingDay.days(of: center.events(in: window.upcomingRange),
                                            schedules: center.showsSchedules ? schedules : [],
                                            in: window.upcomingRange, now: Date(), calendar: window.calendar,
                                            schedulesCalendar: schedulesCalendar)
        if days.isEmpty {
            Text(L10n.string(center.loading.isEmpty ? "Nothing in the coming days" : "Reading the calendar…"))
                .font(.system(size: 12 * scale))
                .foregroundStyle(.secondaryText)
                .padding(.leading, SidebarMetrics.gutterWidth)
                .frame(height: SidebarMetrics.secondaryLineHeight)
        }
        let colors = CalendarColors.byCalendar(center)
        ForEach(days, id: \.day) { day in
            Text(CalendarText.day(day.day, today: window.today, calendar: window.calendar))
                .font(.system(size: 12 * scale))
                .foregroundStyle(.secondaryText)
                .padding(.leading, SidebarMetrics.gutterWidth)
                .frame(height: 22 * scale)
                .accessibilityAddTraits(.isHeader)
            ForEach(day.items) { item in
                switch item {
                case let .event(event):
                    CalendarUpcomingRow(title: CalendarText.title(event), color: colors[event.id.calendar] ?? ParityTheme.accent,
                                        note: event.awaitsAnswer ? L10n.string("Not replied") : nil,
                                        time: event.isAllDay ? L10n.string("All day") : CalendarText.time(event.start, calendar: window.calendar),
                                        isSelected: window.selection == event.id) { onSelectEvent(event) }
                case let .runs(count, from):
                    CalendarUpcomingRow(title: L10n.format("%lld scheduled runs", count), color: nil, note: nil,
                                        time: L10n.format("from %@",
                                                          CalendarText.time(from, calendar: window.calendar)),
                                        isSelected: false) {
                        window.show(from, as: .day)
                        window.selection = nil
                    }
                    .accessibilityHint(L10n.string("Show the day's runs"))
                }
            }
        }
    }

    @ViewBuilder
    private var calendarList: some View {
        ForEach(center.accounts) { account in
            ForEach(CalendarGroup.groups(of: account, calendars: center.calendars)) { group in
                Text(CalendarText.account(account, source: group.source))
                    .font(.system(size: 12 * scale))
                    .foregroundStyle(.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.leading, SidebarMetrics.projectHeaderLeading - SidebarMetrics.rowInset)
                    .frame(height: 24 * scale)
                    .accessibilityAddTraits(.isHeader)
                ForEach(group.calendars) { calendar in
                    CalendarToggleRow(title: calendar.name, color: Color(calendarHex: calendar.color) ?? ParityTheme.accent,
                                      isOn: center.isShown(calendar)) {
                        center.setShown(!center.isShown(calendar), for: calendar)
                    }
                }
            }
            if let failure = center.failure(of: account.id) {
                Button(action: onOpenConnectors) {
                    Text(failure)
                        .font(.system(size: 12 * scale))
                        .foregroundStyle(.secondaryText)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, SidebarMetrics.gutterWidth)
                        .padding(.vertical, 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .parityPointer()
                .accessibilityHint(L10n.string("Opens Settings › Connectors"))
            }
        }
    }

    @ViewBuilder
    private var noAccounts: some View {
        switch center.accountsReading {
        case .known:
            advice(L10n.string("Connect Google Calendar, Outlook Calendar or Apple Calendar in Settings › Connectors to see your calendars here."),
                   button: L10n.string("Open Connectors"), action: onOpenConnectors)
        case .reading:
            Text(L10n.string("Reading the calendar…"))
                .font(.system(size: 12 * scale))
                .foregroundStyle(.secondaryText)
                .padding(.leading, SidebarMetrics.gutterWidth)
                .frame(height: SidebarMetrics.secondaryLineHeight)
        case let .refused(reason):
            advice(reason, button: L10n.string("Try again")) { center.readAccountsAgain?() }
        }
    }

    private func advice(_ message: String, button: String, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(message)
                .font(.system(size: 12 * scale))
                .foregroundStyle(.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            Button(button, action: action)
                .controlSize(.small)
        }
        .padding(.horizontal, SidebarMetrics.projectHeaderLeading - SidebarMetrics.rowInset)
        .padding(.bottom, 12)
    }

    private func heading(_ title: String) -> some View {
        Text(title)
            .font(.system(size: SidebarMetrics.projectHeaderFontSize * scale, weight: .semibold))
            .foregroundStyle(.secondaryText)
            .padding(.leading, SidebarMetrics.projectHeaderLeading - SidebarMetrics.rowInset)
            .frame(height: SidebarMetrics.projectHeaderHeight * scale)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct CalendarUpcomingRow: View {
    let title: String
    let color: Color?
    let note: String?
    let time: String
    let isSelected: Bool
    let action: () -> Void
    @Environment(\.yardletInterfaceScale) private var scale
    @Environment(\.self) private var environment
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 0) {
                SidebarRowLeading {
                    if let color {
                        RoundedRectangle(cornerRadius: 1.5, style: .continuous).fill(color).frame(width: 3, height: 14 * scale)
                    } else {
                        Image(systemName: "clock").font(.system(size: 11 * scale, weight: .medium)).foregroundStyle(.secondaryText)
                    }
                }
                Text(title)
                    .font(.system(size: 13 * scale, weight: isSelected ? .medium : .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .layoutPriority(1)
                Spacer(minLength: 6)
                if let note {
                    Text(note)
                        .font(.system(size: 11 * scale, weight: .medium))
                        .foregroundStyle(ThemeContrast.readableTint(.warningTint,
                            over: ThemeSurface.canvas.resolve(in: environment), in: environment))
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.trailing, 6)
                }
                Text(time).font(.system(size: 12 * scale).monospacedDigit()).foregroundStyle(.secondaryText).lineLimit(1).fixedSize()
            }
            .padding(.trailing, SidebarMetrics.rowTrailingPadding)
            .frame(height: SidebarMetrics.rowHeight * scale)
            .background(isSelected ? AnyShapeStyle(ParityTheme.selectedFill)
                        : (isHovering ? AnyShapeStyle(ParityTheme.hoverFill) : AnyShapeStyle(.clear)),
                        in: SidebarMetrics.rowShape())
            .contentShape(SidebarMetrics.rowShape())
        }
        .buttonStyle(.plain)
        .parityPointer()
        .onHover { isHovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct CalendarToggleRow: View {
    let title: String
    let color: Color
    let isOn: Bool
    var showsClock = false
    let action: () -> Void
    @Environment(\.yardletInterfaceScale) private var scale
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 0) {
                SidebarRowLeading {
                    Image(systemName: isOn ? "checkmark.square.fill" : "square")
                        .font(.system(size: 13 * scale, weight: .medium))
                        .foregroundStyle(isOn ? color : ParityTheme.text2)
                }
                if showsClock {
                    Image(systemName: "clock").font(.system(size: 11 * scale, weight: .medium)).foregroundStyle(.secondaryText)
                        .padding(.trailing, 5)
                }
                Text(title)
                    .font(.system(size: 13 * scale))
                    .foregroundStyle(isOn ? AnyShapeStyle(.primary) : AnyShapeStyle.secondaryText)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .frame(height: SidebarMetrics.rowHeight * scale)
            .background(isHovering ? ParityTheme.hoverFill : .clear, in: SidebarMetrics.rowShape())
            .contentShape(SidebarMetrics.rowShape())
        }
        .buttonStyle(.plain)
        .parityPointer()
        .onHover { isHovering = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityValue(L10n.string(isOn ? "Shown" : "Hidden"))
    }
}
