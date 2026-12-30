import SwiftUI

struct SessionRailInfoHarness: View {
    let content: SessionRailContent
    let actions: SessionRailActions

    private enum Detail { case connectors, usage }

    @State private var detail: Detail?
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var harness: HarnessKind { content.environment.harness }
    private var account: String? { content.settings?.accountName }
    private var accountLabel: String? { content.settings?.accountLabel ?? account }
    private var usage: SessionRailInfoUsage { content.infoUsage }
    private var hasUsageDetails: Bool {
        usage.limits.contains { $0.resetsAt != nil } || !usage.tokens.isEmpty || usage.costUSD != nil
    }
    private var hasItems: Bool { account != nil || content.showsConnectorsInfo || hasUsageDetails }

    var body: some View {
        Group {
            if hasItems {
                SessionRailInfoMenuRow(title: harness.displayName, help: account ?? harness.displayName) {
                    logo
                } items: {
                    items
                } trailing: {
                    accountValue
                }
            } else {
                SessionRailInfoFace { logo } title: { Text(harness.displayName) } trailing: { EmptyView() }
            }
        }
        .accessibilityLabel(harness.displayName)
        .accessibilityValue(account ?? "")
        if !usage.limits.isEmpty {
            SessionRailInfoLimits(limits: usage.limits)
        }
        switch detail {
        case .connectors?:
            if let list = content.connectors {
                SessionRailConnectorsCard(list: list, actions: actions).sessionRailInfoInset()
            }
        case .usage?:
            usageDetails
        case nil:
            EmptyView()
        }
    }

    @ViewBuilder private var logo: some View {
        if let descriptor = HarnessCatalog.descriptor(for: harness) {
            HarnessLogoView(descriptor: descriptor, size: 17 * interfaceScale)
        }
    }

    @ViewBuilder private var accountValue: some View {
        if let account {
            SessionRailInfoValue(text: accountLabel ?? account,
                                 picks: content.switchesAccountMidTask && actions.accountMenu != nil)
        } else {
            SessionRailInfoValue(text: "", picks: true)
        }
    }

    @ViewBuilder private var items: some View {
        if let account {
            Section(L10n.string("Account")) {
                if content.switchesAccountMidTask, let menu = actions.accountMenu {
                    SessionRailAccountMenuItems(menu: menu, currentName: account)
                } else {
                    Text(account)
                }
            }
        }
        if content.showsConnectorsInfo {
            Toggle(L10n.string("Connectors"), isOn: binding(.connectors))
        }
        if hasUsageDetails {
            Toggle(L10n.string("Usage"), isOn: binding(.usage))
        }
    }

    private func binding(_ shown: Detail) -> Binding<Bool> {
        Binding(get: { detail == shown }, set: { isOn in
            withAnimation(ParityMotion.settle(reduceMotion: reduceMotion)) { detail = isOn ? shown : nil }
        })
    }

    @ViewBuilder private var usageDetails: some View {
        ForEach(usage.limits.filter { $0.resetsAt != nil }) { limit in
            SessionRailInfoRow(systemName: nil, title: limit.name) {
                SessionRailInfoValue(text: L10n.format("Resets %@", ProviderNoticeText.resetTime(limit.resetsAt ?? .now)))
            }
        }
        ForEach(usage.tokens) { row in
            SessionRailInfoRow(systemName: nil, title: row.label) {
                SessionRailInfoValue(text: L10n.format("%@ tokens", ComposerContextSummary.tokenText(row.tokens)))
            }
        }
        if let cost = usage.costUSD {
            SessionRailInfoRow(systemName: nil, title: L10n.string("Reported cost")) {
                SessionRailInfoValue(text: String(format: "$%.4f", cost))
            }
        }
    }
}
