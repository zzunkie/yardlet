import SwiftUI

struct BotSidebarSection: View {
    let center: BotCenter
    let agents: PersonalAgentCenter
    let shownAgent: PersonalAgentIdentity?
    var shownBotID: String?
    let openAgent: (PersonalAgentIdentity) -> Void
    let openBot: (String) -> Void
    let add: () -> Void
    @Environment(\.yardletInterfaceScale) private var scale

    private var shownBot: String? {
        if case let .chat(id) = center.screen { return id }
        return shownBotID
    }

    var body: some View {
        if !center.bots.isEmpty || !agents.agents.isEmpty {
            VStack(alignment: .leading, spacing: SidebarMetrics.rowSpacing) {
                header
                ForEach(center.bots) { bot in
                    BotSidebarRow(bot: bot, replies: center.replies[bot.id] ?? 0, isShown: shownBot == bot.id) { openBot(bot.id) }
                }
                ForEach(agents.agents) { agent in
                    BotSidebarAgentRow(agent: agent, avatar: agents.avatar(for: agent),
                                       isShown: shownBot == nil && shownAgent == agent.id) { openAgent(agent.id) }
                }
            }
            .padding(.horizontal, SidebarMetrics.rowInset)
            .padding(.top, 10)
        }
    }

    private var header: some View {
        HStack(spacing: 4) {
            Text(L10n.string("Bots"))
                .font(.system(size: SidebarMetrics.projectHeaderFontSize * scale))
                .foregroundStyle(ParityTheme.text2)
                .lineLimit(1)
            Spacer(minLength: 4)
            DesignIconButton(systemName: "plus", help: L10n.string("New bot"), size: 20, action: add)
                .padding(.trailing, SidebarMetrics.rowTrailingPadding - 4)
        }
        .padding(.leading, SidebarMetrics.projectHeaderLeading - SidebarMetrics.rowInset)
        .frame(height: SidebarMetrics.projectHeaderHeight * scale)
    }
}

private struct BotSidebarRow: View {
    let bot: BotSummary
    let replies: Int
    let isShown: Bool
    let open: () -> Void
    @State private var isHovering = false
    @Environment(\.yardletInterfaceScale) private var scale
    @Environment(\.openWindowItemInNewTab) private var openInNewTab

    private var mood: BotCreatureMood {
        if !bot.isOnline { return .off }
        return replies > 0 ? .done : .rest
    }

    var body: some View {
        Button(action: open) {
            HStack(spacing: 0) {
                SidebarRowLeading {
                    BotLivingFaceView(source: bot.face, size: 20 * scale, mood: mood, animation: .pulse, name: bot.name)
                }
                Text(bot.name)
                    .font(.parity(.control, weight: isShown || replies > 0 ? .medium : .regular, scale: scale))
                    .foregroundStyle(ParityTheme.text)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if !bot.isOnline {
                    Text(L10n.string("Offline")).font(.system(size: 11 * scale)).foregroundStyle(ParityTheme.warningText)
                } else if replies > 0 {
                    Circle().fill(ParityTheme.text).frame(width: 7 * scale, height: 7 * scale)
                        .accessibilityLabel(L10n.string("New reply"))
                }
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
            if let openInNewTab {
                Button(L10n.string("Open in New Tab")) { openInNewTab.open(.bot(bot.id)) }
            }
        }
        .accessibilityLabel(bot.name)
        .accessibilityAddTraits(isShown ? .isSelected : [])
    }
}

private struct BotSidebarAgentRow: View {
    let agent: PersonalAgent
    let avatar: Data?
    let isShown: Bool
    let open: () -> Void
    @State private var isHovering = false
    @Environment(\.yardletInterfaceScale) private var scale
    @Environment(\.openWindowItemInNewTab) private var openInNewTab

    var body: some View {
        Button(action: open) {
            HStack(spacing: 0) {
                SidebarRowLeading {
                    PersonalAgentAvatarView(name: agent.name, data: avatar, plays: false, size: 18 * scale)
                }
                Text(agent.name)
                    .font(.parity(.control, weight: isShown ? .medium : .regular, scale: scale))
                    .foregroundStyle(ParityTheme.text)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if agent.connection == .offline {
                    Text(L10n.string("Not connected")).font(.system(size: 11 * scale)).foregroundStyle(ParityTheme.text2)
                }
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
            if let openInNewTab {
                Button(L10n.string("Open in New Tab")) { openInNewTab.open(.personalAgent(agent.id)) }
            }
        }
        .accessibilityLabel(agent.name)
    }
}
