import SwiftUI

struct ConnectServiceOnboarding: View {
    struct Service: Identifiable {
        let presetID: String
        let symbol: String
        let name: String
        let detail: String
        var id: String { presetID }
    }

    let tab: SidebarTab
    let titleBar: AnyView
    let onConnect: (String) -> Void
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    static func services(for tab: SidebarTab) -> [Service] {
        switch tab {
        case .mail:
            [Service(presetID: "gmail", symbol: "envelope", name: "Gmail", detail: L10n.string("Signs in with your Google account.")),
             Service(presetID: "outlook-mail", symbol: "envelope", name: "Outlook",
                     detail: L10n.string("Signs in with your Microsoft account.")),
             Service(presetID: "imap-mail", symbol: "at", name: L10n.string("Other mail"),
                     detail: L10n.string("Connects Naver, Daum, iCloud and others with an app password."))]
        case .calendar:
            [Service(presetID: "google-calendar", symbol: "calendar", name: "Google Calendar",
                     detail: L10n.string("Signs in with your Google account.")),
             Service(presetID: "outlook-calendar", symbol: "calendar", name: "Outlook Calendar",
                     detail: L10n.string("Signs in with your Microsoft account.")),
             Service(presetID: "apple-calendar", symbol: "calendar", name: L10n.string("Apple Calendar"),
                     detail: L10n.string("Lets Yardlet read the calendars on this Mac."))]
        case .tasks, .notes:
            []
        }
    }

    private var heading: String {
        L10n.string(tab == .mail ? "Connect your mail" : "Connect your calendar")
    }

    private var explanation: String {
        L10n.string(tab == .mail
            ? "Read and answer mail here, and ask an AI to draft a reply."
            : "See your events here. Your next event shows at the top of Home.")
    }

    var body: some View {
        VStack(spacing: 0) {
            titleBar
            ScrollView {
                VStack(alignment: .leading, spacing: ParitySpace.s8) {
                    Text(heading)
                        .font(.parity(.section, scale: interfaceScale))
                        .foregroundStyle(ParityTheme.text)
                        .accessibilityAddTraits(.isHeader)
                    Text(explanation)
                        .font(.parity(.body, scale: interfaceScale))
                        .lineSpacing(5)
                        .foregroundStyle(ParityTheme.text2)
                        .fixedSize(horizontal: false, vertical: true)
                    serviceList.padding(.top, ParitySpace.s12)
                }
                .frame(maxWidth: 480)
                .padding(.horizontal, ParitySpace.s24)
                .padding(.vertical, ParitySpace.s48)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(ParityTheme.canvas)
    }

    private var serviceList: some View {
        let services = Self.services(for: tab)
        return DesignCard(padding: 0) {
            VStack(spacing: 0) {
                ForEach(Array(services.enumerated()), id: \.element.id) { index, service in
                    if index > 0 { DesignRule().padding(.horizontal, ParitySpace.s16) }
                    row(service)
                }
            }
        }
    }

    private func row(_ service: Service) -> some View {
        HStack(spacing: 13) {
            Image(systemName: service.symbol)
                .font(.system(size: 15 * interfaceScale, weight: .medium))
                .foregroundStyle(ParityTheme.accent)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(service.name)
                    .font(.parity(.control, weight: .medium, scale: interfaceScale))
                    .foregroundStyle(ParityTheme.text)
                Text(service.detail)
                    .font(.parity(.caption, scale: interfaceScale))
                    .foregroundStyle(ParityTheme.text2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: ParitySpace.s12)
            Button(L10n.string("Connect…")) { onConnect(service.presetID) }
                .designButton(.secondary, height: DesignMetrics.small)
                .accessibilityLabel(L10n.format("Connect %@", service.name))
        }
        .padding(.horizontal, ParitySpace.s16)
        .padding(.vertical, ParitySpace.s12)
        .frame(minHeight: 60)
    }
}
