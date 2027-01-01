import SwiftUI

struct ConnectServiceOnboarding: View {
    let tab: SidebarTab
    let titleBar: AnyView
    let onConnect: (String) -> Void
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        VStack(spacing: 0) {
            titleBar
            ScrollView {
                VStack(alignment: .leading, spacing: ParitySpace.s8) {
                    Text(tab.connectHeading)
                        .font(.parity(.section, scale: interfaceScale))
                        .foregroundStyle(ParityTheme.text)
                        .accessibilityAddTraits(.isHeader)
                    Text(tab.connectExplanation)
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
        let services = ConnectableService.offered(for: tab)
        return DesignCard(padding: 0) {
            VStack(spacing: 0) {
                ForEach(Array(services.enumerated()), id: \.element.id) { index, service in
                    if index > 0 { DesignRule().padding(.horizontal, ParitySpace.s16) }
                    row(service)
                }
            }
        }
    }

    private func row(_ service: ConnectableService) -> some View {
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
