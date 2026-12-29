import SwiftUI

struct SessionRailInfoSettings: View {
    let content: SessionRailContent
    let actions: SessionRailActions
    @State private var isPreparing = false
    @State private var showsConnectors = false

    var body: some View {
        if let settings = content.settings {
            if let model = settings.model {
                SessionRailInfoRow(systemName: nil, title: L10n.string("Model")) {
                    ComposerModelControl(menu: model.menu, onPrepare: actions.onPrepareSettings,
                                         prepareModels: actions.prepareModels, onSetOption: { id, value in
                        if let choice = model.apply.choice(id: id, value: value) { actions.onChoose(choice) }
                    }, registersTaskFocus: false)
                }
            }
            if case let .selector(selector, canChoose, apply)? = settings.mode {
                SessionRailInfoRow(systemName: nil, title: selector.name) {
                    ComposerModeControl(selector: selector, canChoose: canChoose, isPreparing: $isPreparing,
                                        isDisabled: false, onPrepare: actions.onPrepareSettings) { id, value in
                        if let choice = apply.choice(id: id, value: value) { actions.onChoose(choice) }
                    }
                }
            }
            if let permission = settings.permission {
                SessionRailInfoRow(systemName: nil, title: L10n.string("Permissions")) {
                    ComposerPermissionControl(slot: permission, isPreparing: $isPreparing, isDisabled: false,
                                              onChoose: actions.onChoose, onPrepare: actions.onPrepareSettings,
                                              registersTaskFocus: false)
                }
            }
            if let account = settings.accountName { accountRow(account) }
        }
        if content.showsConnectorsInfo, let list = content.connectors {
            SessionRailInfoRow(systemName: nil, title: L10n.string("Connectors"), opens: true,
                               action: { showsConnectors.toggle() }) {
                SessionRailInfoValue(text: content.rollup(.connectors) ?? "")
            }
            .accessibilityValue(L10n.string(showsConnectors ? "Expanded" : "Collapsed"))
            if showsConnectors {
                SessionRailConnectorsCard(list: list, actions: actions).sessionRailInfoInset()
            }
        }
    }

    @ViewBuilder
    private func accountRow(_ account: String) -> some View {
        if content.switchesAccountMidTask, let menu = actions.accountMenu {
            SessionRailInfoRow(systemName: nil, title: L10n.string("Account")) {
                Menu { SessionRailAccountMenuItems(menu: menu, currentName: account) } label: {
                    SessionRailInfoValue(text: account, picks: true).contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize(horizontal: false, vertical: true)
                .parityPointer()
                .help(account)
                .accessibilityLabel(L10n.string("Account"))
                .accessibilityValue(account)
            }
        } else {
            SessionRailInfoRow(systemName: nil, title: L10n.string("Account"), help: account) {
                SessionRailInfoValue(text: account)
            }
        }
    }
}

struct SessionRailInfoUsageBody: View {
    let content: SessionRailContent
    let actions: SessionRailActions
    @State private var showsContext = false

    var body: some View {
        let usage = content.infoUsage
        if let context = usage.context { contextRow(context) }
        ForEach(usage.limits) { limit in
            SessionRailInfoMeterRow(title: limit.name, value: limitText(limit), fraction: limit.fraction)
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

    @ViewBuilder
    private func contextRow(_ context: SessionRailInfoUsage.Context) -> some View {
        let value = context.fraction.map { "\(Int(($0 * 100).rounded()))%" }
            ?? L10n.format("%@ used", ComposerContextSummary.tokenText(context.usedTokens))
        let row = SessionRailInfoMeterRow(title: L10n.string("Context"), value: value, fraction: context.fraction)
        if let summary = content.context {
            Button { showsContext.toggle() } label: { row.contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .parityPointer()
                .help(L10n.string("Context window"))
                .popover(isPresented: $showsContext, arrowEdge: .leading) {
                    ComposerContextUsageDetails(summary: summary, usage: content.contextUsage,
                                                breakdowns: content.usageBreakdowns, compact: actions.compact,
                                                limit: .make(content.contextLimit, onChoose: actions.onChoose))
                }
        } else {
            row
        }
    }

    private func limitText(_ limit: SessionRailInfoUsage.Limit) -> String {
        let percent = "\(Int((limit.fraction * 100).rounded()))%"
        guard let resetsAt = limit.resetsAt else { return percent }
        return "\(percent) · " + L10n.format("Resets %@", ProviderNoticeText.resetTime(resetsAt))
    }
}
