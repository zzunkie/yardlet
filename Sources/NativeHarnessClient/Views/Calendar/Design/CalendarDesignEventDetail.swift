import SwiftUI

struct CalendarDesignEventDetail: View {
    let event: CalendarEvent
    let info: CalendarInfo?
    let account: CalendarAccount?
    let color: Color
    let calendar: Calendar
    let onRespond: (CalendarResponse) async throws -> Void
    let onAskAgent: () -> Void
    let onClose: () -> Void
    @Environment(\.yardletInterfaceScale) private var scale
    @State private var answering: CalendarResponse?
    @State private var failure: String?

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 14) {
                heading
                if event.response != nil, account?.provider.answersInvitations == true { invitation }
                details
                Button(L10n.string("Hand to an agent…"), action: onAskAgent).designButton(.secondary)
                openInService
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .padding(.bottom, 20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.automatic)
        .frame(width: CalendarEventDetail.width * scale)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(ParityTheme.canvas)
        .overlay(alignment: .leading) { DesignRule(isVertical: true) }
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                Text(CalendarText.title(event))
                    .font(.parity(.section, scale: scale))
                    .foregroundStyle(ParityTheme.text)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                DesignIconButton(systemName: "xmark", help: L10n.string("Close"), action: onClose)
            }
            Text(CalendarText.when(event, calendar: calendar))
                .font(.parity(.control, scale: scale).monospacedDigit())
                .foregroundStyle(ParityTheme.text2)
                .fixedSize(horizontal: false, vertical: true)
            if let info {
                HStack(spacing: 7) {
                    Capsule().fill(color).frame(width: 3, height: 14 * scale)
                    Text(CalendarText.place(info, account: account))
                        .font(.parity(.control, scale: scale))
                        .foregroundStyle(ParityTheme.text)
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private var invitation: some View {
        DesignCard(padding: DesignCalendarMetrics.detailPadding) {
            VStack(alignment: .leading, spacing: 10) {
                Text(CalendarText.answer(event.response))
                    .font(.parity(.control, scale: scale))
                    .foregroundStyle(ParityTheme.text)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    if event.response != .declined {
                        Button(L10n.string("Decline invitation")) { answer(.declined) }
                            .designButton(.secondary, height: DesignMetrics.small)
                    }
                    if event.response != .accepted {
                        Button(L10n.string("Accept invitation")) { answer(.accepted) }
                            .designButton(event.awaitsAnswer ? .primary : .secondary, height: DesignMetrics.small)
                    }
                    if answering != nil { DesignSpinner(size: 12) }
                }
                .disabled(answering != nil)
                if let failure {
                    Text(failure)
                        .font(.parity(.caption, scale: scale))
                        .foregroundStyle(ParityTheme.statusBad)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func answer(_ response: CalendarResponse) {
        answering = response
        failure = nil
        Task {
            do {
                try await onRespond(response)
            } catch {
                failure = error.localizedDescription
            }
            answering = nil
        }
    }

    @ViewBuilder
    private var details: some View {
        let people = CalendarText.people(event)
        let notes = event.notes?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let location = event.location?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        if people != nil || event.conferenceURL != nil || location != nil || notes != nil {
            DesignCard(padding: DesignCalendarMetrics.detailPadding) {
                VStack(alignment: .leading, spacing: 9) {
                    if let people { line("person.2", people) }
                    if let url = event.conferenceURL {
                        Button { OutsideBrowser.open(url) } label: { line("video", CalendarText.conference(url), isLink: true) }
                            .buttonStyle(.plain)
                            .parityPointer()
                            .help(url.absoluteString)
                    }
                    if let location { line("mappin.and.ellipse", location) }
                    if let notes { line("text.alignleft", notes, limit: 6) }
                }
            }
        }
    }

    private func line(_ symbol: String, _ text: String, limit: Int? = nil, isLink: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 11 * scale, weight: .medium))
                .foregroundStyle(ParityTheme.text2)
                .frame(width: 16 * scale)
                .centeredOnCapHeight(ofTextSize: 13 * scale)
                .accessibilityHidden(true)
            Text(text)
                .font(.parity(.control, weight: isLink ? .medium : nil, scale: scale))
                .foregroundStyle(ParityTheme.text)
                .underline(isLink, color: ParityTheme.text2)
                .lineLimit(limit)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var openInService: some View {
        if let account, let (title, open) = CalendarEventDetail.serviceLink(event, account: account) {
            Button(action: open) {
                HStack(spacing: 5) {
                    Text(title)
                    Image(systemName: "arrow.up.forward").font(.system(size: 10 * scale, weight: .semibold))
                }
            }
            .designButton(.quiet, height: DesignMetrics.small)
            .padding(.leading, -12)
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
