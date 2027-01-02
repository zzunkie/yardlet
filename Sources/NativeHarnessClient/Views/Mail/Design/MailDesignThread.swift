import SwiftUI

struct MailDesignThread: View {
    let thread: MailThread
    let account: MailAccount
    let center: MailboxCenter
    @Bindable var window: MailWindowState
    let reading: MailReadingState
    var role: MailFolderRole? = .inbox
    var failure: String?
    let actions: MailActions
    @Environment(\.yardletInterfaceScale) private var scale

    static let readingWidth: CGFloat = DesignMailMetrics.column

    private var showsInlineReply: Bool {
        window.composition?.prefersInline(for: thread) == true
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if role?.isSetAside == true { setAsideNote }
                if let failure {
                    Text(failure)
                        .font(.parity(.caption, scale: scale))
                        .foregroundStyle(ParityTheme.statusBad)
                        .fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(account.address) · \(account.serviceName)")
                        .font(.parity(.caption, scale: scale))
                        .foregroundStyle(ParityTheme.text2)
                        .lineLimit(1)
                    Text(MailText.subject(thread.summary.subject))
                        .font(.parity(.section, scale: scale))
                        .foregroundStyle(ParityTheme.text)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .accessibilityAddTraits(.isHeader)
                }
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(thread.messages.enumerated()), id: \.element.id) { index, message in
                        if index > 0 { DesignRule() }
                        let isLast = message.id == MailReadingState.last(of: thread)?.id
                        if reading.isOpen(message, in: thread) {
                            MailDesignMessage(message: message, thread: thread, account: account, role: role, center: center, reading: reading,
                                              actions: actions,
                                              fold: isLast || message.isDraft ? nil : { reading.expanded.remove(message.id) })
                                .padding(.vertical, 14)
                        } else {
                            MailDesignFoldedMessage(message: message, me: account.address) {
                                reading.expanded.insert(message.id)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: Self.readingWidth, alignment: .leading)
            .padding(.horizontal, DesignMailMetrics.side)
            .padding(.top, 16)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { replyBar }
        .background(ParityTheme.canvas)
    }

    private var setAsideNote: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: role == .spam ? "exclamationmark.octagon" : "trash")
                .foregroundStyle(role == .spam ? ParityTheme.statusBad : ParityTheme.text2)
                .accessibilityHidden(true)
            Text(L10n.string(role == .spam
                             ? "This message is in Spam. Check who sent it before opening its links or files."
                             : "This message is in the Trash."))
                .foregroundStyle(ParityTheme.text)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .font(.parity(.control, scale: scale))
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(ParityTheme.card, in: RoundedRectangle(cornerRadius: ParityRadius.row, style: .continuous))
    }

    @ViewBuilder private var replyBar: some View {
        if showsInlineReply {
            MailDesignInlineReply(center: center, window: window, thread: thread)
                .frame(maxWidth: 668)
                .padding(.horizontal, 14)
                .padding(.bottom, 14)
                .padding(.top, 22)
                .frame(maxWidth: .infinity)
                .background { DesignBarFade() }
        } else if let last = thread.messages.last(where: { !$0.isDraft }) {
            let replyAll = last.to.count + last.cc.count > 1
            ViewThatFits(in: .horizontal) {
                replyRow(last, showsTrigger: true, replyAll: replyAll, iconsOnly: false)
                replyRow(last, showsTrigger: false, replyAll: replyAll, iconsOnly: false)
                replyRow(last, showsTrigger: false, replyAll: replyAll, iconsOnly: true)
            }
            .frame(maxWidth: 668)
            .padding(.horizontal, 14)
            .padding(.bottom, 14)
            .frame(maxWidth: .infinity)
            .background { DesignBarFade() }
        }
    }

    private func replyRow(_ last: MailMessage, showsTrigger: Bool, replyAll: Bool, iconsOnly: Bool) -> some View {
        HStack(spacing: 8) {
            if showsTrigger {
                let trigger = L10n.format("Mail reply to %@", MailText.name(last.from, me: account.address))
                Button { actions.compose(thread, last, .reply) } label: {
                    Text(trigger)
                        .font(.parity(.body, scale: scale))
                        .foregroundStyle(ParityTheme.text2)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .parityPointer()
                .accessibilityLabel(trigger)
                .frame(minWidth: 120)
                .layoutPriority(-1)
            } else {
                Spacer(minLength: 0)
            }
            if role?.isSetAside != true {
                if !center.availableDraftAgents().isEmpty {
                    Button(L10n.string("Ask an agent to draft")) {
                        window.openAIDraftPrompt(for: thread, in: center)
                    }
                    .designButton(.secondary)
                } else {
                    Button(L10n.string("Ask an agent")) { actions.askAgent(thread) }.designButton(.secondary)
                }
            }
            if iconsOnly {
                DesignIconButton(systemName: "arrowshape.turn.up.right", help: L10n.string("Mail forward"),
                                 size: DesignMetrics.button) { actions.compose(thread, last, .forward) }
                if replyAll {
                    DesignIconButton(systemName: "arrowshape.turn.up.left.2", help: L10n.string("Mail reply all"),
                                     size: DesignMetrics.button) { actions.compose(thread, last, .replyAll) }
                }
            } else {
                Button(L10n.string("Mail forward")) { actions.compose(thread, last, .forward) }.designButton(.quiet)
                if replyAll {
                    Button(L10n.string("Mail reply all")) { actions.compose(thread, last, .replyAll) }.designButton(.secondary)
                }
            }
            Button(L10n.string("Mail reply")) { actions.compose(thread, last, .reply) }.designButton(.primary)
        }
        .padding(.leading, showsTrigger ? 18 : 10)
        .padding(.trailing, 10)
        .frame(height: DesignMailMetrics.replyBar * scale)
        .designFloating(in: Capsule())
    }
}
