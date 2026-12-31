import SwiftUI

struct BotChatView: View {
    let center: BotCenter
    let botID: String
    @State private var text = ""
    @State private var focused: String?
    @Environment(\.yardletInterfaceScale) private var scale

    private var rows: [BotChatRow] { center.rows[botID] ?? [] }
    private var bot: BotSummary? { center.bot(botID) }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        let previous = index > 0 ? rows[index - 1] : nil
                        if BotChatRows.startsNewDay(row, after: previous) {
                            BotDateRule(date: row.date).padding(.top, index == 0 ? 0 : 16).padding(.bottom, 16)
                        } else {
                            Spacer().frame(height: row.isNote && previous?.isNote == true ? 7 : 16)
                        }
                        BotChatRowView(row: row, botID: botID, center: center, isFocused: focused == row.id) { seed in
                            text = seed
                        }
                        .id(row.id)
                    }
                    if center.working.contains(botID), let bot {
                        HStack(spacing: 8) {
                            BotLivingFaceView(source: bot.face, size: 22, mood: .work, animation: .continuous, name: bot.name)
                            Text(L10n.string("Working on it…"))
                                .font(.parity(.control, scale: scale))
                                .foregroundStyle(ParityTheme.text2)
                        }
                        .padding(.top, 16)
                        .id("working")
                    }
                }
                .frame(maxWidth: DesignMetrics.column)
                .padding(.horizontal, 28)
                .padding(.top, 16)
                .padding(.bottom, 20)
                .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.bottom)
            .scrollIndicators(.never)
            .onChange(of: rows.count) { _, _ in
                guard focused == nil else { return }
                withAnimation { proxy.scrollTo(center.working.contains(botID) ? "working" : rows.last?.id, anchor: .bottom) }
            }
            .onChange(of: center.focus, initial: true) { _, source in jump(to: source, proxy: proxy) }
            .onChange(of: rows) { _, _ in jump(to: center.focus, proxy: proxy) }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { bottom }
        .task(id: botID) { await center.reload(botID) }
    }

    private var bottom: some View {
        VStack(spacing: 9) {
            if let bot, center.held(in: center.botParty(bot.id)) > 0 {
                BotContinueCard(held: center.held(in: center.botParty(bot.id)),
                                onContinue: { center.continueChain(in: center.botParty(botID)) },
                                onStop: { center.stopChain(in: center.botParty(botID)) })
            }
            if let proposal = center.rules[botID] {
                BotRuleChangeCard(proposal: proposal, name: bot?.name ?? "", agent: bot?.agent, center: center,
                                  takesConfirm: center.confirmTarget(botID, composing: text) == .rule,
                                  takesEscape: center.escapeTarget(botID) == .rule)
            }
            ForEach(center.drafts[botID] ?? []) { card in
                BotDraftCardView(card: card, center: center, takesConfirm: center.confirmTarget(botID, composing: text) == .draft(card.id),
                                 takesEscape: center.escapeTarget(botID) == .draft(card.id)) {
                    text = L10n.format("Change the draft “%@”: ", card.draft.content.subject)
                }
            }
            BotSayComposer(name: bot?.name ?? "", text: $text, center: center, botID: botID, send: {
                center.send(text, to: botID)
                text = ""
            })
        }
        .frame(maxWidth: DesignMetrics.column + 28)
        .padding(.horizontal, 14)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity)
        .background(alignment: .bottom) { ParityTheme.canvas.frame(height: 50) }
    }

    private func jump(to source: BotSourceRef?, proxy: ScrollViewProxy) {
        guard let source, let position = source.position,
              let row = rows.first(where: { ($0.position ?? -1) >= position }) else { return }
        focused = row.id
        center.clearFocus()
        withAnimation { proxy.scrollTo(row.id, anchor: .center) }
        Task {
            try? await Task.sleep(for: .seconds(2))
            if focused == row.id { withAnimation { focused = nil } }
        }
    }
}
