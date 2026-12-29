import AppKit
import SwiftUI

struct PersonalAgentSidebarActions {
    var open: (PersonalAgentIdentity) -> Void = { _ in }
    var openInNewTab: (PersonalAgentIdentity) -> Void = { _ in }
    var openInSplitView: ((PersonalAgentIdentity) -> Void)? = nil
    var accounts: () -> Void = {}
    var refresh: () -> Void = {}
}

struct PersonalAgentSidebarSection: View {
    @Bindable var center: PersonalAgentCenter
    let accounts: [AccountChoice]
    @Binding var accountID: String
    @Binding var isExpanded: Bool
    let shown: PersonalAgentIdentity?
    let actions: PersonalAgentSidebarActions
    @Environment(\.yardletInterfaceScale) private var scale
    @Environment(\.personalAgentWatch) private var watch

    var body: some View {
        VStack(alignment: .leading, spacing: SidebarMetrics.rowSpacing) {
            header
            if isExpanded {
                ForEach(center.agents) { agent in
                    PersonalAgentSidebarRow(center: center, agent: agent, isShown: shown == agent.id, actions: actions)
                }
                status
            }
        }
        .padding(.horizontal, SidebarMetrics.rowInset)
        .padding(.top, 10)
    }

    private var header: some View {
        HStack(spacing: 4) {
            PersonalAgentSidebarHeading(isExpanded: isExpanded, hasUnread: watch?.hasUnread == true) {
                withAnimation(.easeInOut(duration: 0.16)) { isExpanded.toggle() }
            }
            if isExpanded {
                if accounts.count > 1 { accountMenu.layoutPriority(1) }
                Group {
                    if center.isLoading {
                        ProgressView().controlSize(.mini)
                    } else {
                        Button(action: actions.refresh) {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 10 * scale, weight: .semibold))
                                .foregroundStyle(.secondaryText)
                        }
                        .buttonStyle(.borderless)
                        .parityPointer()
                        .help(L10n.string("Refresh"))
                        .accessibilityLabel(L10n.string("Refresh personal agents"))
                    }
                }
                .frame(width: 20 * scale, height: 20 * scale)
                .padding(.trailing, SidebarMetrics.rowTrailingPadding - 4)
            }
        }
    }

    private var accountMenu: some View {
        let title = accounts.first { $0.id == accountID }?.title ?? "ChatGPT"
        return Menu {
            ForEach(accounts) { account in
                Button(account.title) { accountID = account.id }
            }
            Divider()
            Button(L10n.string("Accounts…"), action: actions.accounts)
        } label: {
            HStack(spacing: 3 * scale) {
                Text(title)
                    .font(.system(size: 11 * scale))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "chevron.down")
                    .font(.system(size: 7 * scale, weight: .semibold))
            }
            .foregroundStyle(.secondaryText)
            .frame(height: 20 * scale)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .parityPointer()
        .frame(maxWidth: 110 * scale, alignment: .trailing)
        .help(L10n.string("ChatGPT account"))
        .accessibilityLabel(L10n.string("ChatGPT account"))
        .accessibilityValue(title)
    }

    @ViewBuilder
    private var status: some View {
        if let failure = center.failure, center.agents.isEmpty {
            PersonalAgentSidebarNote(text: failure.message) {
                if failure == .signInRequired || failure == .runtimeUnavailable {
                    PersonalAgentTextButton(title: L10n.string("Open Accounts"), action: actions.accounts)
                } else {
                    PersonalAgentTextButton(title: failure == .accountChanged ? L10n.string("Reconnect")
                                                : L10n.string("Try again"), action: actions.refresh)
                }
            }
        } else if center.agents.isEmpty, center.isLoading || !center.hasLoaded {
            PersonalAgentSidebarNote(text: L10n.string("Loading personal agents…")) { EmptyView() }
        } else if center.agents.isEmpty {
            PersonalAgentSidebarNote(text: L10n.string("No personal agents in this account")) { EmptyView() }
        }
    }
}

private struct PersonalAgentSidebarHeading: View {
    let isExpanded: Bool
    let hasUnread: Bool
    let toggle: () -> Void
    @State private var isHovering = false
    @Environment(\.yardletInterfaceScale) private var scale
    @Environment(\.personalAgentWatch) private var watch

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 4) {
                Text(L10n.string("Personal agents"))
                    .font(.system(size: SidebarMetrics.projectHeaderFontSize * scale))
                    .foregroundStyle(isHovering ? AnyShapeStyle(.primary) : .secondaryText)
                    .lineLimit(1)
                    .fixedSize()
                DisclosureCaret(isOpen: isExpanded, size: 8 * scale)
                    .foregroundStyle(.secondaryText)
                    .opacity(!isExpanded || isHovering ? 1 : 0)
                if !isExpanded, let watch { PersonalAgentUnreadMark(watch: watch).padding(.leading, 2) }
                Spacer(minLength: 4)
            }
            .padding(.leading, SidebarMetrics.projectHeaderLeading - SidebarMetrics.rowInset)
            .frame(height: SidebarMetrics.projectHeaderHeight * scale)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .parityPointer()
        .onRestingHover { isHovering = $0 }
        .accessibilityLabel(L10n.string("Personal agents"))
        .accessibilityValue([L10n.string(isExpanded ? "Expanded" : "Collapsed"), hasUnread ? L10n.string("Unread") : ""]
            .filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityAddTraits(.isHeader)
        .accessibilitySortPriority(ParityAccessibility.sidebarPrimary - 0.75)
    }
}

private struct PersonalAgentSidebarNote<Action: View>: View {
    let text: String
    @ViewBuilder let action: () -> Action
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(text)
                .font(.system(size: 12 * scale))
                .foregroundStyle(.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            action().padding(.leading, -6)
        }
        .padding(.leading, SidebarMetrics.projectHeaderLeading - SidebarMetrics.rowInset)
        .padding(.trailing, SidebarMetrics.rowTrailingPadding)
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}

private struct PersonalAgentSidebarRow: View {
    let center: PersonalAgentCenter
    let agent: PersonalAgent
    let isShown: Bool
    let actions: PersonalAgentSidebarActions
    @State private var isHovering = false
    @Environment(\.yardletInterfaceScale) private var scale
    @Environment(\.personalAgentWatch) private var watch

    var body: some View {
        let paused = center.isPaused(agent)
        let working = center.motion(for: agent) == .working
        Button(action: open) {
            HStack(spacing: 0) {
                SidebarRowLeading {
                    PersonalAgentAvatarView(name: agent.name, data: center.avatar(for: agent),
                                            sheet: center.spriteSheet(for: agent),
                                            motion: center.motion(for: agent), size: 18 * scale)
                }
                Text(agent.name)
                    .font(.parity(.control, weight: isShown ? .medium : .regular, scale: scale))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if agent.connection == .offline {
                    Text(L10n.string("Offline")).font(.system(size: 11 * scale)).foregroundStyle(ParityTheme.warningText)
                } else if paused {
                    Text(L10n.string("Paused")).font(.system(size: 11 * scale)).foregroundStyle(.tertiaryText)
                } else if working {
                    Text(L10n.string("Working")).font(.system(size: 11 * scale)).foregroundStyle(.secondaryText)
                }
                if let watch { PersonalAgentUnreadMark(watch: watch, agent: agent.id).padding(.leading, 6) }
            }
            .padding(.trailing, SidebarMetrics.rowTrailingPadding)
            .frame(height: SidebarMetrics.rowHeight * scale)
            .contentShape(Rectangle())
            .background(isShown ? AnyShapeStyle(ParityTheme.selectedFill)
                        : isHovering ? AnyShapeStyle(ParityTheme.hoverFill) : AnyShapeStyle(.clear),
                        in: SidebarMetrics.rowShape())
        }
        .buttonStyle(.plain)
        .parityPointer()
        .onHover { isHovering = $0 }
        .contextMenu {
            Button(L10n.string("Open in New Tab")) { actions.openInNewTab(agent.id) }
            if let split = actions.openInSplitView {
                Button(L10n.string("Open in Split View")) { split(agent.id) }
            }
        }
        .accessibilityLabel(agent.name)
        .accessibilityValue([agent.connection == .offline ? L10n.string("Offline")
                                : paused ? L10n.string("Paused") : working ? L10n.string("Working") : "",
                             watch?.unread[agent.id]?.accessibilityName ?? ""]
            .filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityAddTraits(isShown ? .isSelected : [])
    }

    private func open() {
        if let event = NSApp.currentEvent, event.modifierFlags.contains(.command),
           [.leftMouseDown, .leftMouseUp].contains(event.type) {
            return actions.openInNewTab(agent.id)
        }
        actions.open(agent.id)
    }
}
