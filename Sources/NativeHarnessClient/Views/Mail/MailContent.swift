import SwiftUI

struct MailActions {
    var compose: (MailThread, MailMessage, MailComposition.Kind) -> Void = { _, _, _ in }
    var editDraft: (MailThread, MailMessage) -> Void = { _, _ in }
    var sendDraft: (MailThread, MailMessage) -> Void = { _, _ in }
    var discardDraft: (MailThread, MailMessage) -> Void = { _, _ in }
    var askAgent: (MailThread) -> Void = { _ in }
    var openOriginal: (URL) -> Void = { _ in }
    var openLink: (URL) -> Void = { _ in }
    var openSettings: () -> Void = {}
}

struct MailContent: View {
    let center: MailboxCenter
    @Bindable var window: MailWindowState
    let actions: MailActions
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        Group {
            if let composition = window.composition,
               !(NewDesign.isOn && composition.prefersInline(for: window.thread)) {
                MailComposeView(center: center, window: window)
            } else if let shown = window.attachments.shown {
                MailAttachmentPreview(viewer: window.attachments, item: shown, openLink: actions.openLink)
            } else if NewDesign.isOn, case let picked = window.picked(in: center), !picked.isEmpty {
                MailDesignSelection(threads: picked, center: center, window: window)
            } else if center.accounts.isEmpty {
                noAccounts
            } else if NewDesign.isOn, let thread = window.thread, let account = center.account(thread.summary.id.accountID) {
                MailDesignThread(thread: thread, account: account, center: center, window: window, reading: window.reading,
                                 role: window.readingRole(in: center),
                                 failure: window.failure?.message, actions: actions)
                    .id(thread.summary.id)
            } else if let thread = window.thread, let account = center.account(thread.summary.id.accountID) {
                MailThreadView(thread: thread, account: account,
                               role: window.searchResults == nil ? center.folder(window.mailbox)?.role ?? .inbox : .inbox,
                               failure: window.failure?.message, actions: actions, apply: { window.apply($0, in: center) })
                    .id(thread.summary.id)
            } else if window.isOpening {
                loading(nil)
            } else if let failure = window.failure {
                placeholder(systemName: "exclamationmark.triangle", title: L10n.string("This message could not be read"),
                            detail: failure.message, action: L10n.string("Try again")) {
                    window.select(window.selection, in: center)
                }
            } else {
                placeholder(systemName: "envelope", title: L10n.string("Mail"),
                            detail: L10n.string("Choose a message on the left."))
            }
        }
        .background(ParityTheme.canvas)
        .overlay(alignment: .bottom) { if NewDesign.isOn { MailDesignNotices(center: center, window: window) } }
        .background { if NewDesign.isOn { MailDesignKeys(center: center, window: window) } }
        .environment(\.mailAttachmentViewer, window.attachments)
        .onChange(of: MailAttachmentKey(window.thread), initial: true) { window.attachments.follow(window.thread, in: center) }
        .onChange(of: center.reach) { window.attachments.follow(window.thread, in: center) }
        .onAppear { window.attachments.follow(window.thread, in: center) }
        .onDisappear { window.attachments.leave() }
    }

    @ViewBuilder
    private var noAccounts: some View {
        switch center.accountsReading {
        case .known:
            placeholder(systemName: "envelope", title: L10n.string("No accounts in the mailbox"),
                        detail: L10n.string("Connect Gmail, Outlook or another mail account in Settings › Connectors, and its inbox shows here."),
                        action: L10n.string("Open Connectors"), perform: actions.openSettings)
        case .reading:
            loading(L10n.string("Loading mail…"))
        case let .refused(reason):
            placeholder(systemName: "exclamationmark.triangle", title: L10n.string("Mail"), detail: reason,
                        action: L10n.string("Try again")) { center.readAccountsAgain?() }
        }
    }

    private func loading(_ label: String?) -> some View {
        Group {
            if NewDesign.isOn {
                DesignSpinner(size: 16, label: label ?? L10n.string("In progress"))
            } else if let label {
                ProgressView().controlSize(.small).accessibilityLabel(label)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func placeholder(systemName: String, title: String, detail: String, action: String? = nil,
                             perform: @escaping () -> Void = {}) -> some View {
        if NewDesign.isOn {
            VStack(spacing: 12) {
                Image(systemName: systemName).font(.system(size: 30 * scale)).foregroundStyle(ParityTheme.text2)
                Text(title).font(.parity(.section, scale: scale)).foregroundStyle(ParityTheme.text)
                Text(detail).font(.parity(.body, scale: scale)).foregroundStyle(ParityTheme.text2)
                    .multilineTextAlignment(.center).frame(maxWidth: 380 * scale)
                if let action { Button(action, action: perform).designButton(.secondary) }
            }
            .padding(32)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 12) {
                Image(systemName: systemName).font(.system(size: 34)).foregroundStyle(.secondaryText)
                Text(title).font(.title3.weight(.medium))
                Text(detail).foregroundStyle(.secondaryText).multilineTextAlignment(.center).frame(maxWidth: 380)
                if let action { Button(action, action: perform) }
            }
            .font(.system(size: 13))
            .padding(32)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct MailThreadView: View {
    let thread: MailThread
    let account: MailAccount
    var role: MailFolderRole = .inbox
    var failure: String?
    let actions: MailActions
    let apply: (MailThreadChange) -> Void
    @State private var expanded: Set<String> = []
    @Environment(\.yardletInterfaceScale) private var scale

    static let readingWidth: CGFloat = 760

    var body: some View {
        VStack(spacing: 0) {
            bar
            Rectangle().fill(ParityTheme.separator).frame(height: 1)
            if role.isSetAside { setAsideNote }
            if let failure {
                Text(failure)
                    .font(.system(size: 12 * scale))
                    .foregroundStyle(.badTint)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text(MailText.subject(thread.summary.subject))
                        .font(.system(size: 20 * scale, weight: .semibold))
                        .textSelection(.enabled)
                        .padding(.bottom, 14)
                    ForEach(thread.messages) { message in
                        let isLast = message.id == lastMessageID
                        if isLast || expanded.contains(message.id) || message.isDraft {
                            MailMessageView(message: message, thread: thread, me: account.address, actions: actions,
                                            fold: isLast || message.isDraft ? nil : { expanded.remove(message.id) })
                        } else {
                            MailFoldedMessage(message: message, me: account.address) { expanded.insert(message.id) }
                        }
                        Rectangle().fill(ParityTheme.separator).frame(height: 1)
                    }
                    replyButtons.padding(.top, 16)
                }
                .frame(maxWidth: Self.readingWidth, alignment: .leading)
                .padding(.horizontal, ParityTheme.conversationInset)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity)
            }
        }
    }

    private var lastMessageID: String? {
        thread.messages.last { !$0.isDraft }?.id ?? thread.messages.last?.id
    }

    private var bar: some View {
        HStack(spacing: 2) {
            Text("\(account.address) · \(account.serviceName)")
                .font(.system(size: 12 * scale))
                .foregroundStyle(.secondaryText)
                .lineLimit(1)
            Spacer(minLength: 12)
            switch role {
            case .spam:
                textButton(L10n.string("Not spam"), systemName: "tray.and.arrow.down") { apply(.notSpam) }
            case .trash:
                textButton(L10n.string("Move out of the Trash"), systemName: "arrow.uturn.backward") { apply(.untrash) }
            default:
                accentButton(L10n.string("Ask an agent"), systemName: "sparkles") { actions.askAgent(thread) }
            }
            if role == .inbox {
                barButton(L10n.string("Archive"), systemName: "archivebox") { apply(.archived) }
            }
            barButton(L10n.string(thread.summary.isUnread ? "Mark as read" : "Mark as unread"),
                      systemName: thread.summary.isUnread ? "envelope.open" : "envelope.badge") {
                apply(.read(thread.summary.isUnread))
            }
            if role != .trash {
                barButton(L10n.string(thread.summary.isStarred ? "Remove star" : "Star"),
                          systemName: thread.summary.isStarred ? "star.fill" : "star") {
                    apply(.starred(!thread.summary.isStarred))
                }
            }
            if let url = thread.webURL {
                barButton(L10n.string(account.provider == .outlook ? "Open in Outlook" : "Open in Gmail"),
                          systemName: "arrow.up.right.square") { actions.openOriginal(url) }
            }
        }
        .padding(.horizontal, 16)
        .frame(height: ParityTheme.paneToolbarHeight)
    }

    private func barButton(_ title: String, systemName: String, action: @escaping () -> Void) -> some View {
        ParityIconButton(systemName: systemName, help: title, action: action)
    }

    private func textButton(_ title: String, systemName: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ParityComposerControl(title: title, systemName: systemName, tint: .primary).fixedSize()
        }
        .buttonStyle(.plain)
        .parityPointer()
        .padding(.trailing, 4)
    }

    private func accentButton(_ title: String, systemName: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: systemName)
                    .font(.system(size: 11.5 * scale, weight: .semibold))
                Text(title)
                    .font(.parity(.control, weight: .medium, scale: scale))
                    .lineLimit(1)
            }
            .foregroundStyle(ParityTheme.accentText)
            .padding(.horizontal, 9)
            .frame(height: 26 * scale)
            .background(ParityTheme.accentSoftFill, in: RoundedRectangle(cornerRadius: ParityRadius.control, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: ParityRadius.control, style: .continuous)
                    .strokeBorder(ParityTheme.accent.opacity(0.20), lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
            .contentShape(RoundedRectangle(cornerRadius: ParityRadius.control, style: .continuous))
        }
        .buttonStyle(.plain)
        .parityPointer()
        .padding(.trailing, 4)
    }

    private var setAsideNote: some View {
        HStack(spacing: 8) {
            Image(systemName: role == .spam ? "exclamationmark.octagon" : "trash")
                .foregroundStyle(role == .spam ? Color.badTint : ParityTheme.text2)
            Text(L10n.string(role == .spam
                             ? "This message is in Spam. Check who sent it before opening its links or files."
                             : "This message is in the Trash."))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .font(.system(size: 12.5 * scale))
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(role == .spam ? Color.red.opacity(0.08) : ParityTheme.subtleFill)
        .overlay(alignment: .bottom) { Rectangle().fill(ParityTheme.separator).frame(height: 1) }
    }

    @ViewBuilder private var replyButtons: some View {
        if let last = thread.messages.last(where: { !$0.isDraft }) {
            HStack(spacing: 8) {
                replyButton(L10n.string("Mail reply"), systemName: "arrowshape.turn.up.left") {
                    actions.compose(thread, last, .reply)
                }
                if last.to.count + last.cc.count > 1 {
                    replyButton(L10n.string("Mail reply all"), systemName: "arrowshape.turn.up.left.2") {
                        actions.compose(thread, last, .replyAll)
                    }
                }
                replyButton(L10n.string("Mail forward"), systemName: "arrowshape.turn.up.right") {
                    actions.compose(thread, last, .forward)
                }
            }
        }
    }

    private func replyButton(_ title: String, systemName: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemName)
                .font(.system(size: 12.5 * scale, weight: .medium))
                .padding(.horizontal, 12)
                .frame(height: 29 * scale)
                .background(ParityTheme.elevated, in: RoundedRectangle(cornerRadius: ParityRadius.control, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: ParityRadius.control, style: .continuous)
                        .strokeBorder(ParityTheme.strongSeparator, lineWidth: 1)
                }
                .contentShape(RoundedRectangle(cornerRadius: ParityRadius.control, style: .continuous))
        }
        .buttonStyle(.plain)
        .parityPointer()
    }
}

struct MailMessageView: View {
    let message: MailMessage
    let thread: MailThread
    let me: String
    let actions: MailActions
    var fold: (() -> Void)?
    @Environment(\.yardletInterfaceScale) private var scale
    @Environment(\.mailAttachmentViewer) private var attachments
    @Environment(\.self) private var environment
    @State private var htmlHeight: CGFloat = 40
    @State private var showsRemoteContent = false

    var body: some View {
        let content = VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                MailSenderInitial(address: message.from, size: 30 * scale)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(MailText.name(message.from, me: me)).font(.system(size: 13.5 * scale, weight: .semibold))
                        if message.from.name != nil {
                            Text(message.from.address).font(.system(size: 12 * scale)).foregroundStyle(.secondaryText)
                        }
                        Spacer(minLength: 8)
                        if message.isDraft {
                            Text(L10n.string("Draft"))
                                .font(.system(size: 12 * scale, weight: .semibold))
                                .foregroundStyle(ThemeContrast.readableTint(.warningTint,
                                    over: ThemeSurface.elevated.resolve(in: environment), in: environment))
                        }
                        Text(MailText.messageTime(message.date))
                            .font(.system(size: 12 * scale).monospacedDigit()).foregroundStyle(.secondaryText)
                    }
                    .lineLimit(1)
                    Text(MailText.recipients(of: message, me: me)).font(.system(size: 12 * scale)).foregroundStyle(.secondaryText).lineLimit(2)
                }
                .contentShape(Rectangle())
                .onTapGesture { fold?() }
            }
            body(of: message)
                .padding(.leading, 30 * scale + 10)
            if !message.attachments.isEmpty, let attachments {
                MailAttachmentList(message: message, viewer: attachments)
                    .padding(.leading, 30 * scale + 10)
            }
            if message.isDraft {
                HStack(spacing: 8) {
                    Button(L10n.string("Send")) { actions.sendDraft(thread, message) }
                        .buttonStyle(MailPrimaryButtonStyle())
                    Button { actions.editDraft(thread, message) } label: {
                        ParityComposerControl(title: L10n.string("Mail edit draft"), tint: .primary).fixedSize()
                    }
                    .buttonStyle(.plain)
                    Button { actions.discardDraft(thread, message) } label: {
                        ParityComposerControl(title: L10n.string("Mail discard draft"), tint: .primary).fixedSize()
                    }
                    .buttonStyle(.plain)
                }
                .padding(.leading, 30 * scale + 10)
            }
        }
        if message.isDraft {
            content
                .padding(.vertical, 14)
                .padding(.leading, 16)
                .padding(.trailing, 14)
                .background(ParityTheme.elevated, in: RoundedRectangle(cornerRadius: ParityRadius.surface, style: .continuous))
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(Color.orange)
                        .frame(width: 3)
                }
                .clipShape(RoundedRectangle(cornerRadius: ParityRadius.surface, style: .continuous))
                .parityElevatedSurface(cornerRadius: ParityRadius.surface)
                .padding(.vertical, 12)
        } else {
            content
                .padding(.vertical, 16)
        }
    }

    @ViewBuilder private func body(of message: MailMessage) -> some View {
        if let html = message.html, !html.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                if !showsRemoteContent, MailHTMLDocument.hasRemoteContent(html) {
                    HStack(spacing: 8) {
                        Image(systemName: "photo").foregroundStyle(.secondaryText)
                        Text(L10n.string("Images in this message are not loaded, so its sender cannot tell it was read."))
                            .foregroundStyle(.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                        Button(L10n.string("Show images")) { showsRemoteContent = true }
                            .parityLinkButton()
                    }
                    .font(.system(size: 12 * scale))
                }
                MailHTMLBody(html: html, fallbackText: message.text, allowsRemoteContent: showsRemoteContent,
                             openLink: actions.openLink, height: $htmlHeight)
                    .frame(height: htmlHeight)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
        } else {
            Text(message.text)
                .font(.system(size: 13.5 * scale))
                .lineSpacing(4)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct MailFoldedMessage: View {
    let message: MailMessage
    let me: String
    let open: () -> Void
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        Button(action: open) {
            HStack(spacing: 10) {
                MailSenderInitial(address: message.from, size: 30 * scale)
                Text(MailText.name(message.from, me: me)).font(.system(size: 13 * scale, weight: .semibold)).lineLimit(1)
                Text(message.snippet).font(.system(size: 13 * scale)).foregroundStyle(.secondaryText).lineLimit(1)
                Spacer(minLength: 8)
                Text(MailText.listTime(message.date)).font(.system(size: 12 * scale)).foregroundStyle(.secondaryText)
            }
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .parityPointer()
        .accessibilityLabel(message.from.displayName)
        .accessibilityValue(message.snippet)
    }
}

struct MailSenderInitial: View {
    let address: MailAddress
    var size: CGFloat = Self.size
    static let size: CGFloat = 28

    var body: some View {
        let tint = MailSenderMark.tint(of: address)
        Text(MailSenderMark.letter(of: address))
            .font(.system(size: max(10, size * 0.46), weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Color(red: tint.red, green: tint.green, blue: tint.blue), in: Circle())
            .accessibilityHidden(true)
    }
}

struct MailPrimaryButtonStyle: ButtonStyle {
    @Environment(\.yardletInterfaceScale) private var scale

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5 * scale, weight: .medium))
            .foregroundStyle(ParityTheme.onAccentButton)
            .padding(.horizontal, 12)
            .frame(minHeight: 26 * scale)
            .background(ParityTheme.accentButtonFill.opacity(configuration.isPressed ? 0.85 : 1),
                        in: RoundedRectangle(cornerRadius: ParityRadius.control, style: .continuous))
            .parityPointer()
    }
}

struct MailAttachmentKey: Equatable {
    let thread: MailThreadKey?
    let files: [[MailAttachment]]

    init(_ thread: MailThread?) {
        self.thread = thread?.summary.id
        files = thread?.messages.map(\.attachments) ?? []
    }
}

extension EnvironmentValues {
    @Entry var mailAttachmentViewer: MailAttachmentViewer? = nil
}
