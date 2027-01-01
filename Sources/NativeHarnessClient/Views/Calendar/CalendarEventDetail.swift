import AppKit
import SwiftUI

struct CalendarEventDetail: View {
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

    static let width: CGFloat = DesignCalendarMetrics.detailWidth

    var body: some View {
        if NewDesign.isOn {
            CalendarDesignEventDetail(event: event, info: info, account: account, color: color, calendar: calendar,
                                      onRespond: onRespond, onAskAgent: onAskAgent, onClose: onClose)
                .id(event.id)
        } else {
            legacy
        }
    }

    private var legacy: some View {
        VStack(alignment: .leading, spacing: 14 * scale) {
            heading
            Rectangle().fill(ParityTheme.separator).frame(height: 1)
            if event.response != nil, account?.provider.answersInvitations == true { invitation }
            details
            Rectangle().fill(ParityTheme.separator).frame(height: 1)
            Button(L10n.string("Hand to an agent…"), action: onAskAgent)
                .buttonStyle(.bordered)
                .controlSize(.regular)
            Spacer(minLength: 0)
            openInService
        }
        .padding(20 * scale)
        .frame(width: Self.width * scale, alignment: .topLeading)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(ParityTheme.innerRail)
        .overlay(alignment: .top) { Rectangle().fill(color.opacity(0.9)).frame(height: 3) }
        .overlay(alignment: .leading) { Rectangle().fill(ParityTheme.separator).frame(width: 1) }
        .id(event.id)
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 6 * scale) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(CalendarText.title(event))
                    .font(.system(size: 18 * scale, weight: .semibold))
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ParityIconButton(systemName: "xmark", help: L10n.string("Close"), action: onClose)
                    .environment(\.parityHeaderControls, true)
                    .centeredOnCapHeight(ofTextSize: 18 * scale)
            }
            Text(CalendarText.when(event, calendar: calendar))
                .font(.system(size: 13 * scale))
                .foregroundStyle(.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            if let info {
                HStack(spacing: 6) {
                    Circle().fill(color).frame(width: 8, height: 8)
                    Text(CalendarText.place(info, account: account))
                        .font(.system(size: 13 * scale))
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private var invitation: some View {
        VStack(alignment: .leading, spacing: 8 * scale) {
            Text(CalendarText.answer(event.response)).font(.system(size: 13 * scale))
            HStack(spacing: 8) {
                if event.response != .accepted { answerButton(.accepted, L10n.string("Accept invitation"), prominent: event.awaitsAnswer) }
                if event.response != .declined { answerButton(.declined, L10n.string("Decline invitation"), prominent: false) }
                if answering != nil { ProgressView().controlSize(.small) }
            }
            .disabled(answering != nil)
            if let failure {
                Text(failure)
                    .font(.system(size: 12 * scale))
                    .foregroundStyle(.badTint)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func answerButton(_ response: CalendarResponse, _ title: String, prominent: Bool) -> some View {
        let button = Button(title) { answer(response) }.controlSize(.regular)
        if prominent { button.parityProminentButton() } else { button.buttonStyle(.bordered) }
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

    private var details: some View {
        VStack(alignment: .leading, spacing: 6 * scale) {
            if let people = CalendarText.people(event) {
                line("person.2", people)
            }
            if let url = event.conferenceURL {
                Button { OutsideBrowser.open(url) } label: {
                    line("video", CalendarText.conference(url))
                }
                .buttonStyle(.plain)
                .parityPointer()
                .help(url.absoluteString)
            }
            if let location = event.location {
                line("mappin.and.ellipse", location)
            }
            if let notes = event.notes?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
                line("text.alignleft", notes, limit: 6)
            }
        }
    }

    private func line(_ symbol: String, _ text: String, limit: Int? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 11 * scale, weight: .medium))
                .foregroundStyle(.secondaryText)
                .frame(width: 16 * scale)
                .centeredOnCapHeight(ofTextSize: 13 * scale)
                .accessibilityHidden(true)
            Text(text)
                .font(.system(size: 13 * scale))
                .lineLimit(limit)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var openInService: some View {
        if let account, let (title, open) = Self.serviceLink(event, account: account) {
            Button(action: open) {
                HStack(spacing: 4) {
                    Text(title)
                    Image(systemName: "arrow.up.forward").font(.system(size: 10 * scale, weight: .semibold))
                }
                .font(.system(size: 12 * scale))
                .foregroundStyle(.secondaryText)
            }
            .buttonStyle(.plain)
            .parityPointer()
        }
    }

    static func serviceLink(_ event: CalendarEvent, account: CalendarAccount) -> (String, () -> Void)? {
        if account.provider == .apple {
            return (L10n.string("Open in Calendar"), {
                NSWorkspace.shared.open(URL(filePath: "/System/Applications/Calendar.app", directoryHint: .isDirectory))
            })
        }
        return CalendarText.webLink(event, account: account).map { link in (link.title, { OutsideBrowser.open(link.url) }) }
    }
}
