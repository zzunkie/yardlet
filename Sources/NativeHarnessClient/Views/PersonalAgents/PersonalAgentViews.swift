import AppKit
import SwiftUI

private struct PersonalAgentLiveAvatar: View {
    let live: PersonalAgentCenter?
    let agent: PersonalAgent
    let data: Data?
    let sheet: PersonalAgentSpriteSheet?
    var plays = true
    let size: CGFloat

    var body: some View {
        PersonalAgentAvatarView(name: agent.name, data: data, sheet: sheet,
                                motion: live?.motion(for: agent) ?? .idle, plays: plays, size: size)
    }
}

private struct PersonalAgentLiveLabel: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let live: PersonalAgentCenter?
    let agent: PersonalAgent
    let reconnecting: Bool

    var body: some View {
#if DEBUG
        let _ = ViewBodyCensus.note(.personalAgentStatus)
#endif
        if reconnecting { Text(L10n.string("Reconnecting")).font(.yardlet(.caption, scale: interfaceScale)).foregroundStyle(.secondary) }
        else if let label = (live?.status(for: agent) ?? PersonalAgentStatus(live: nil, isPaused: agent.isPaused)).label {
            Text(label).font(.yardlet(.caption, scale: interfaceScale)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
        }
    }
}

private struct PersonalAgentLivePause: View {
    let live: PersonalAgentCenter?
    let agent: PersonalAgent

    var body: some View {
        if live?.isPaused(agent) ?? agent.isPaused { Text(L10n.string("Paused")).foregroundStyle(.secondary) }
    }
}

struct PersonalAgentAvatarView: View {
    let name: String
    let data: Data?
    var sheet: PersonalAgentSpriteSheet? = nil
    var motion: PersonalAgentSpriteLayout.Motion = .idle
    var plays = true
    let size: CGFloat
    @State private var image: NSImage?
    @State private var frames: PersonalAgentSpriteFrames?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let maximumPixels = 2_048

    var body: some View {
#if DEBUG
        let _ = ViewBodyCensus.note(.personalAgentAvatar)
#endif
        Group {
            if let frames, plays, !reduceMotion {
                PersonalAgentSpriteAvatar(frames: frames, motion: motion, size: size)
            } else if let frames {
                Image(decorative: frames.still, scale: 1).resizable().interpolation(.medium)
            } else {
                ZStack {
                    if let image {
                        Image(nsImage: image).resizable().interpolation(.high).scaledToFill()
                    } else {
                        Circle().fill(ParityTheme.selectedFill)
                        Text(name.first.map { String($0).uppercased() } ?? "·")
                            .font(.system(size: size * 0.46, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                .clipShape(Circle())
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        .task(id: data) { image = data.flatMap(Self.decode) }
        .task(id: sheet.map(ObjectIdentifier.init)) {
            frames = nil
            guard let sheet else { return }
            let decoded = await PersonalAgentSpriteFrames.decoded(sheet)
            guard !Task.isCancelled else { return }
            frames = decoded
        }
    }

    static func decode(_ data: Data) -> NSImage? {
        guard let image = NSImage(data: data), let rep = image.representations.first,
              (1...maximumPixels).contains(rep.pixelsWide), (1...maximumPixels).contains(rep.pixelsHigh) else { return nil }
        return image
    }
}

struct PersonalAgentsContent: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Bindable var center: PersonalAgentCenter
    var showing: PersonalAgentIdentity? = nil
    var showingName: String? = nil
    var accountTitle: String? = nil
    var showsDetails: Binding<Bool>? = nil
    let onRetry: () -> Void
    let onAccounts: () -> Void
    @State private var preview: PersonalAgentPreviewFile?
    @State private var attachmentFailure: PersonalAgentFailure?
    @State private var outputFailure: PersonalAgentOutputFailure?
    @State private var opening: Task<Void, Never>?
    @State private var openingEpoch = 0
    @Environment(\.personalAgentOriginalOpener) private var opener
    @State private var loadingAttachment = false
    @State private var width: CGFloat = 0
    @State private var ownDetails = false
    @State private var raisesDetails = false
    @Environment(\.personalAgentHeaderChrome) private var chrome

    private var detailsFit: Bool {
        width >= 500 + PersonalAgentDetailsPanel.width
    }
    private var detailsShown: Bool {
        get { showsDetails?.wrappedValue ?? ownDetails }
        nonmutating set { if let showsDetails { showsDetails.wrappedValue = newValue } else { ownDetails = newValue } }
    }
    private var showsDetailsBeside: Bool { detailsFit && detailsShown }
    private var showsDetailsRaised: Bool { !detailsFit && raisesDetails }

    var body: some View {
#if DEBUG
        let _ = ViewBodyCensus.note(.personalAgentContent)
#endif
        Group {
            if let agent = center.selected, let conversation = center.conversation, showing.map({ $0 == agent.id }) ?? true {
                HStack(spacing: 0) {
                    let reading = center.activityReading.flatMap { $0.agentID == agent.id ? $0 : nil }
                    ZStack {
                        PersonalAgentConversationView(agent: agent, conversation: conversation,
                            avatar: center.avatar(for: agent),
                            sheet: center.spriteSheet(for: agent),
                            live: center,
                            playsPet: reading == nil,
                            reconnecting: center.isReconnecting,
                            connectionFailure: center.providerFailures[agent.provider] ?? center.failure,
                            showsDetails: showsDetailsBeside || showsDetailsRaised,
                            isLoadingAttachment: loadingAttachment,
                            attachmentFailure: attachmentFailure,
                            send: { Task { await center.send() } },
                            files: PersonalAgentComposerFiles(
                                target: { center.fileTarget() },
                                attach: { sources, target in Task { await center.attach(sources, to: target) } },
                                attachImage: { encode, target in Task { await center.attachImage(to: target, encode: encode) } },
                                retry: { center.retryUploads() },
                                remove: { center.removeFile($0) }),
                            open: open,
                            images: PersonalAgentImageLoader(
                                cached: { center.cachedThumbnail(of: $0, size: $1, for: agent.id) },
                                load: { await center.thumbnail(of: $0, size: $1, for: agent.id) },
                                retry: { center.retryThumbnail(of: $0, size: $1, for: agent.id) }),
                            refresh: {
                                if center.failure ?? center.providerFailures[agent.provider] != nil { onRetry() }
                                else {
                                    Task { await center.refreshConversation() }
                                    center.refreshDetails()
                                }
                            },
                            loadOlder: { Task { await center.refreshConversation(older: true) } },
                            toggleDetails: toggleDetails,
                            requestActions: requestActions,
                            replyActions: PersonalAgentReplyActions(
                                open: { center.openReplies(to: $0, target: $1) },
                                close: { center.closeReplies() },
                                loadOlder: { Task { await center.loadOlderReplies() } },
                                refresh: { Task { await center.refreshFocusedReplies() } }))
                            .id(agent.id)
                            .opacity(reading == nil ? 1 : 0)
                            .disabled(reading != nil)
                            .accessibilityHidden(reading != nil)
                        if let reading {
                            PersonalAgentActivityView(agent: agent, reading: reading,
                                showsDetails: showsDetailsBeside || showsDetailsRaised,
                                close: { center.closeActivity() },
                                reload: { center.reloadActivity() },
                                loadEarlierTurns: { center.loadEarlierActivityTurns() },
                                loadItems: { center.loadActivityItems(of: $0) },
                                retryItems: { center.retryActivityItems() },
                                toggleDetails: toggleDetails)
                                .id(reading.activity.id)
                        }
                    }
                    if showsDetailsBeside {
                        details(agent: agent, conversation: conversation)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if showsDetailsRaised {
                        SessionRailRaisedLayer(onDismiss: dismissRaisedDetails) {
                            details(agent: agent, conversation: conversation, close: dismissRaisedDetails)
                        }
                        .padding(.top, chrome?.height ?? PersonalAgentConversationView.headerHeight)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
                .background(PersonalAgentWindowVisibility { [center] in center.setVisible($0, reporter: $1) })
            } else {
                VStack(spacing: 0) {
                    if let showingName {
                        PersonalAgentHeader {
                            Text(showingName).font(.parity(.control, weight: .semibold, scale: interfaceScale)).lineLimit(1)
                            PersonalAgentHeaderGap()
                        }
                    }
                    placeholder
                }
            }
        }
        .background(ParityTheme.canvas)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onChange(of: detailsFit) { _, _ in raisesDetails = false }
        .sheet(item: $preview) { file in
            PersonalAgentAttachmentPreview(file: file) { preview = nil }
        }
        .onChange(of: center.selected?.id) { _, _ in stopOpening() }
        .onChange(of: center.isLoading) { _, loading in if loading { stopOpening() } }
    }

    private var shownFailure: PersonalAgentFailure? {
        showing.flatMap { center.providerFailures[$0.provider] } ?? center.failure
    }

    private var isMissing: Bool {
        guard let showing, center.hasLoaded, !center.isLoading, shownFailure == nil else { return false }
        return !center.agents.contains { $0.id == showing }
    }

    private var placeholder: some View {
        VStack(spacing: 14) {
            Image(systemName: "circle.dotted").font(.system(size: 38 * interfaceScale)).foregroundStyle(.secondary)
            Text(showingName ?? L10n.string("Personal agents")).font(.yardlet(.title2, scale: interfaceScale).weight(.medium))
            if isMissing {
                Text(L10n.string("This personal agent is not in the chosen account."))
                    .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 360)
                Button(L10n.string("Open Accounts"), action: onAccounts)
            } else if center.isLoading || (showing != nil && !center.hasLoaded && shownFailure == nil) {
                ProgressView().controlSize(.small)
                Text(L10n.string("Loading personal agents…")).foregroundStyle(.secondary)
            } else if let failure = shownFailure {
                Text(failure.message).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .frame(maxWidth: 360)
                if failure == .signInRequired || failure == .runtimeUnavailable {
                    Button(L10n.string("Open Accounts"), action: onAccounts)
                } else {
                    Button(failure == .accountChanged ? L10n.string("Reconnect") : L10n.string("Try again"),
                           action: onRetry)
                }
            } else if center.hasLoaded, center.agents.isEmpty {
                Text(L10n.string("Create your dot in ChatGPT, then refresh here."))
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
            } else if showing != nil {
                ProgressView().controlSize(.small)
            }
        }
        .font(.system(size: 13 * interfaceScale))
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func details(agent: PersonalAgent, conversation: PersonalAgentConversation,
                         close: (() -> Void)? = nil) -> some View {
        PersonalAgentDetailsPanel(agent: agent, avatar: center.avatar(for: agent), sheet: center.spriteSheet(for: agent),
                                  live: center, accountTitle: accountTitle,
            details: center.details,
            isLoadingAttachment: loadingAttachment,
            outputActions: PersonalAgentOutputActions(open: openOutput, start: { center.startOutputs() },
                                                      readEarlier: { center.readEarlierOutputs() },
                                                      retry: { center.retryOutputs() }),
            outputFailure: outputFailure,
            retry: { center.refreshDetails() },
            loadMoreActivity: { Task { await center.loadMoreActivity() } },
            openedActivityID: center.activityReading?.activity.id,
            openActivity: { center.openActivity($0) },
            startThreads: { center.startThreads() },
            openThread: { center.openThread($0) },
            close: close)
    }

    private var requestActions: PersonalAgentRequestActions {
        PersonalAgentRequestActions(
            respond: { item, result in Task { await center.respond(to: item, with: result) } },
            check: { item in Task { await center.checkInputRequest(item) } },
            choose: { id, index in Task { await center.chooseOption(index, in: id) } },
            retryOption: { Task { await center.retryOptionReply() } },
            openLink: { url in (opener ?? .live).openWeb(url) })
    }

    private func dismissRaisedDetails() {
        guard showsDetailsRaised else { return }
        withAnimation(.easeInOut(duration: 0.18)) { raisesDetails = false }
    }

    private func toggleDetails() {
        withAnimation(.easeInOut(duration: 0.18)) {
            if detailsFit { detailsShown.toggle() } else { raisesDetails.toggle() }
        }
    }

    private func open(_ attachment: PersonalAgentAttachment) {
        guard let agent = center.selected else { return }
        preview(for: agent, failed: { attachmentFailure = $0 }) { try await center.download(attachment, for: agent.id) }
    }

    private func openOutput(_ output: PersonalAgentOutput) {
        guard let agent = center.selected else { return }
        outputFailure = nil
        let failed: (PersonalAgentFailure) -> Void = { outputFailure = .init(output: output, failure: $0) }
        switch output.kind {
        case let .messageFile(attachment): preview(for: agent, failed: failed) { try await center.download(attachment, for: agent.id) }
        case let .remoteFile(file, _): preview(for: agent, failed: failed) { try await center.download(file, for: agent.id) }
        case let .link(url):
            if PersonalAgentOutputScan.namesItsOwnComputer(url) { failed(.remoteAddress) }
            else if !(opener ?? .live).openWeb(url) { failed(.unavailable) }
        }
    }

    private func preview(for agent: PersonalAgent, failed: @escaping (PersonalAgentFailure) -> Void,
                         _ read: @escaping @MainActor () async throws -> PersonalAgentDownload) {
        guard !loadingAttachment else { return }
        loadingAttachment = true
        attachmentFailure = nil
        openingEpoch += 1
        let epoch = openingEpoch
        let generation = center.generation
        let isCurrent = { openingEpoch == epoch && center.generation == generation && center.selected?.id == agent.id }
        opening = Task {
            do {
                let download = try await read()
                guard isCurrent(), !Task.isCancelled else { return }
                preview = try PersonalAgentPreviewFile(download: download)
            } catch {
                guard isCurrent(), !Task.isCancelled else { return }
                failed(error as? PersonalAgentFailure ?? .attachmentUnavailable)
            }
            if isCurrent() { loadingAttachment = false; opening = nil }
        }
    }

    private func stopOpening() {
        opening?.cancel()
        opening = nil
        openingEpoch += 1
        loadingAttachment = false
        outputFailure = nil
    }
}

@MainActor
struct PersonalAgentOriginalOpener {
    var appLocation: @MainActor () -> URL?
    var openWeb: @MainActor (URL) -> Bool
    var openApp: @MainActor (URL, @escaping @MainActor (Bool) -> Void) -> Void

    static let live = PersonalAgentOriginalOpener(appLocation: DotsApp.location, openWeb: DotsApp.openWeb,
                                                  openApp: DotsApp.openHome)
}

private struct PersonalAgentOriginalOpenerKey: EnvironmentKey {
    static let defaultValue: PersonalAgentOriginalOpener? = nil
}

private struct PersonalAgentWatchKey: EnvironmentKey {
    static let defaultValue: PersonalAgentWatch? = nil
}

extension EnvironmentValues {
    var personalAgentWatch: PersonalAgentWatch? {
        get { self[PersonalAgentWatchKey.self] }
        set { self[PersonalAgentWatchKey.self] = newValue }
    }
}

extension PersonalAgentUnread {
    var accessibilityName: String { L10n.string(self == .request ? "Needs your input" : "Unread") }
}

struct PersonalAgentUnreadMark: View {
    let watch: PersonalAgentWatch
    var agent: PersonalAgentIdentity?
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        let mark: PersonalAgentUnread? = if let agent { watch.unread[agent] } else { watch.hasUnread ? .message : nil }
        if let mark {
            Circle()
                .fill(mark == .request ? Color.orange : ParityTheme.accent)
                .frame(width: 6 * scale, height: 6 * scale)
                .accessibilityHidden(true)
        }
    }
}

extension EnvironmentValues {
    var personalAgentOriginalOpener: PersonalAgentOriginalOpener? {
        get { self[PersonalAgentOriginalOpenerKey.self] }
        set { self[PersonalAgentOriginalOpenerKey.self] = newValue }
    }
}

struct PersonalAgentConversationView: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let agent: PersonalAgent
    @Bindable var conversation: PersonalAgentConversation
    var avatar: Data?
    var sheet: PersonalAgentSpriteSheet?
    var live: PersonalAgentCenter?
    var playsPet = true
    var reconnecting = false
    var connectionFailure: PersonalAgentFailure?
    var showsDetails = false
    var isLoadingAttachment = false
    var attachmentFailure: PersonalAgentFailure?
    let send: () -> Void
    var files = PersonalAgentComposerFiles()
    let open: (PersonalAgentAttachment) -> Void
    var images = PersonalAgentImageLoader()
    let refresh: () -> Void
    let loadOlder: () -> Void
    var toggleDetails: () -> Void = {}
    var requestActions = PersonalAgentRequestActions()
    var replyActions = PersonalAgentReplyActions()
    @Environment(\.yardletInterfaceScale) private var scale
    @Environment(\.personalAgentOriginalOpener) private var opener
    @State private var historyHeight: CGFloat = 0
    @State private var dotsApp: URL?
    @State private var openFailed = false

    static let headerHeight: CGFloat = ParityTheme.paneToolbarHeight
    static let runSpacing: CGFloat = 4

    private var original: PersonalAgentOriginalOpener { opener ?? .live }

    var body: some View {
#if DEBUG
        let _ = ViewBodyCensus.note(.personalAgentConversation)
#endif
        VStack(spacing: 0) {
            PersonalAgentHeader {
                PersonalAgentLiveAvatar(live: live, agent: agent, data: avatar, sheet: sheet, plays: playsPet, size: 24)
                VStack(alignment: .leading, spacing: 0) {
                    Text(agent.name).font(.parity(.control, weight: .semibold, scale: scale)).lineLimit(1)
                    PersonalAgentLiveLabel(live: live, agent: agent, reconnecting: reconnecting)
                }
                PersonalAgentHeaderGap()
                if agent.capabilities.contains(.originalApp) { originalMenu }
                ParityHeaderButton(systemName: "arrow.clockwise", help: L10n.string("Refresh"), action: refresh)
                    .disabled(conversation.isLoading)
                    .accessibilityLabel(L10n.string("Refresh conversation"))
                ParityHeaderButton(systemName: "sidebar.right",
                                   help: L10n.string(showsDetails ? "Hide details" : "Show details"),
                                   isOn: showsDetails, action: toggleDetails)
                    .accessibilityLabel(L10n.string(showsDetails ? "Hide details" : "Show details"))
            }
            if let failure = conversation.failure ?? connectionFailure {
                PersonalAgentNotice(text: failure.message) {
                    Button(L10n.string("Try again"), action: refresh)
                }
                .conversationColumn().padding(.bottom, 8)
            }
            ConversationScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if conversation.before != nil || conversation.olderFailure != nil {
                        olderMessages
                    }
                    if !conversation.loaded, conversation.isLoading, conversation.messages.isEmpty {
                        ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(.vertical, 30)
                    }
                    let messages = conversation.visibleMessages
                    let days = PersonalAgentDayDivider.days(in: messages)
                    ForEach(Array(messages.enumerated()), id: \.element.id) { index, message in
                        let previous = index == 0 ? nil : messages[index - 1]
                        let day = days[index]
                        let startsRun = previous == nil || previous?.author != message.author || day != nil
                        VStack(alignment: .leading, spacing: ConversationLayout.turnSpacing) {
                            if let day { PersonalAgentDayDivider(date: day) }
                            messageRow(message, startsRun: startsRun)
                        }
                        .padding(.top, index == 0 ? 0 : startsRun ? ConversationLayout.turnSpacing : Self.runSpacing)
                        .id(message.id)
                    }
                    if conversation.loaded, messages.isEmpty {
                        Text(L10n.string("No messages yet")).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity).padding(.vertical, 30)
                    }
                }
                .scrollTargetLayout()
                .conversationColumn()
                .padding(.top, 16)
                .padding(.bottom, ConversationLayout.bottomPadding)
            }
            .defaultScrollAnchor(.bottom)
            .scrollPosition(id: $conversation.anchor)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { historyHeight = $0 }
            if let attachmentFailure {
                PersonalAgentNotice(text: attachmentFailure.message, isWorking: isLoadingAttachment)
                    .conversationColumn().padding(.bottom, 4)
            } else if openFailed {
                PersonalAgentNotice(text: L10n.string("Dots could not be opened."), isWorking: isLoadingAttachment)
                    .conversationColumn().padding(.bottom, 4)
            } else if isLoadingAttachment {
                ProgressView().controlSize(.small).padding(.bottom, 4)
            }
            if conversation.optionReply.storageFailed || conversation.optionReply.pending != nil && !showsWaitingQuestion {
                PersonalAgentOptionAnswerStatus(reply: conversation.optionReply, showsQuestion: showsWaitingQuestion,
                                                actions: requestActions)
                    .conversationColumn().padding(.top, 6)
            }
            PersonalAgentReplyArea(conversation: conversation, viewportHeight: historyHeight, actions: replyActions,
                                   rows: PersonalAgentReplyRows(
                look: .init(agent: agent.id, name: agent.name,
                            avatar: (agent.avatar?.version ?? "") + "|" + String(avatar?.count ?? -1),
                            sheet: sheet.map(ObjectIdentifier.init), isLoadingAttachment: isLoadingAttachment),
                inputs: { replyRowInputs($0, startsRun: $1) },
                content: { AnyView(messageRow($0, startsRun: $1, inThread: true)) })) { focus, keys, escape in
                PersonalAgentComposer(draft: conversation.draft, agentName: agent.name, send: send, files: files,
                                      allowsFiles: conversation.allowsAttachments && agent.capabilities.contains(.attachments), focusRequest: focus, replyKeys: keys,
                                      onEscape: escape, stops: agent.capabilities.contains(.stopTurn) ? live : nil)
            }
                .conversationColumn().padding(.top, 6).padding(.bottom, 16)
        }
        .background(ParityTheme.canvas)
        .task { dotsApp = original.appLocation() }
    }

    private var originalMenu: some View {
        ParityHeaderMenu(systemName: "arrow.up.right.square", help: L10n.string("Open in Dots")) {
            if let page = DotsLinks.web(for: agent) {
                Button(L10n.string("Open This Dot on the Web")) { openWeb(page) }
            }
            if let dotsApp {
                Button(L10n.string("Open Dots Home in ChatGPT")) {
                    openFailed = false
                    original.openApp(dotsApp) { openFailed = !$0 }
                }
            }
        }
    }

    private func openWeb(_ page: URL) {
        openFailed = !original.openWeb(page)
    }

    @ViewBuilder
    private func unsupportedLink(_ message: PersonalAgentMessage) -> some View {
        if !message.isDeleted, message.isUnsupported || message.attachments.contains(where: { !$0.opensHere && $0.url == nil }),
           agent.capabilities.contains(.originalApp), let page = DotsLinks.web(for: agent) {
            PersonalAgentChip(title: L10n.string("Open This Dot on the Web"), systemName: "arrow.up.right.square",
                              alignsTrailing: message.author == .person) { openWeb(page) }
        }
    }

    private var olderMessages: some View {
        HStack(spacing: 8) {
            if conversation.isLoading, conversation.loaded {
                ProgressView().controlSize(.small)
                Text(L10n.string("Loading earlier messages…"))
            } else if let failure = conversation.olderFailure {
                Text(L10n.string("Earlier messages could not be loaded."))
                    .help(failure.message)
                PersonalAgentTextButton(title: L10n.string("Try again"), action: readEarlier)
            } else {
                PersonalAgentTextButton(title: L10n.string("Load earlier messages"), action: readEarlier)
            }
        }
        .font(.yardlet(.caption, scale: scale))
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity)
        .frame(height: 28)
        .padding(.bottom, ConversationLayout.turnSpacing)
        .onAppear { if conversation.olderFailure == nil { readEarlier() } }
    }

    private func readEarlier() {
        guard !conversation.isLoading else { return }
        conversation.anchor = conversation.visibleMessages.first?.id
        loadOlder()
    }

    private func canReply(to message: PersonalAgentMessage, inThread: Bool) -> Bool {
        !inThread && !message.isDeleted && conversation.allowsReplies && agent.capabilities.contains(.replies)
    }

    @ViewBuilder
    private func quote(of message: PersonalAgentMessage, inThread: Bool) -> some View {
        if !inThread, conversation.replies.quoted.contains(message.id), let quote = conversation.replies.quote(for: message) {
            PersonalAgentReplyQuoteView(quote: quote, alignsTrailing: message.author == .person) {
                replyActions.open(message.id, message.replyToMessageID)
            }
        }
    }

    @ViewBuilder
    private func replyIndicator(of message: PersonalAgentMessage, inThread: Bool) -> some View {
        if !inThread, let count = conversation.replies.indicators[message.id] {
            PersonalAgentReplyIndicator(count: count) { replyActions.open(message.id, nil) }
        }
    }

    @ViewBuilder
    private func messageRow(_ message: PersonalAgentMessage, startsRun: Bool, inThread: Bool = false) -> some View {
        let replies = canReply(to: message, inThread: inThread)
        Group {
            if message.author == .person { personRow(message, inThread: inThread) }
            else { otherRow(message, startsRun: startsRun, inThread: inThread) }
        }
        .contextMenu {
            if replies { Button(L10n.string("Reply")) { replyActions.open(message.id, nil) } }
        }
        .accessibilityActions {
            if !message.isDeleted, !message.text.isEmpty {
                Button(L10n.string("Copy message")) { TranscriptClipboard.copy(message.text) }
            }
            if replies { Button(L10n.string("Reply")) { replyActions.open(message.id, nil) } }
        }
    }

    private func messageActions(_ message: PersonalAgentMessage, inThread: Bool) -> PersonalAgentMessageActions {
        PersonalAgentMessageActions(
            copyText: message.isDeleted ? "" : message.text,
            sentAt: !message.isDeleted && message.text.isEmpty ? message.createdAt : nil,
            reply: canReply(to: message, inThread: inThread) ? { replyActions.open(message.id, nil) } : nil,
            timeFirst: message.author == .person)
    }

    @ViewBuilder
    private func personRow(_ message: PersonalAgentMessage, inThread: Bool) -> some View {
        VStack(alignment: .trailing, spacing: 4) {
            quote(of: message, inThread: inThread)
            images(of: message)
                .padding(.leading, ConversationLayout.sentMessageLeadingSpace)
            if message.isDeleted || !message.text.isEmpty {
                HStack(alignment: .bottom, spacing: 8) {
                    Spacer(minLength: ConversationLayout.sentMessageLeadingSpace)
                    if let sentAt = message.createdAt { PersonalAgentBubbleTime(date: sentAt, alignsTrailing: true) }
                    Group {
                        if message.isDeleted {
                            Text(L10n.string("Message deleted")).italic().foregroundStyle(ParityTheme.onAccentButton.opacity(0.75))
                        } else {
                            Text(message.text).textSelection(.enabled).foregroundStyle(ParityTheme.onAccentButton)
                        }
                    }
                    .font(ParityTheme.conversationFont(scale: scale))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(PersonalAgentBubble.padding)
                    .background(ParityTheme.accentButtonFill, in: PersonalAgentBubble.shape)
                    .frame(maxWidth: PersonalAgentBubble.maximumWidth, alignment: .trailing)
                    .layoutPriority(1)
                }
            }
            attachments(of: message)
            unsupportedLink(message)
            replyIndicator(of: message, inThread: inThread)
            messageActions(message, inThread: inThread)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .modifier(RevealsActionsOnHover())
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.string("You"))
    }

    @ViewBuilder
    private func otherRow(_ message: PersonalAgentMessage, startsRun: Bool, inThread: Bool) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Group {
                if startsRun {
                    PersonalAgentAvatarView(name: author(message.author),
                                            data: message.author == .agent ? avatar : nil,
                                            sheet: message.author == .agent ? sheet : nil, plays: false,
                                            size: PersonalAgentBubble.avatarSize)
                } else {
                    Color.clear
                }
            }
            .frame(width: PersonalAgentBubble.avatarSize, height: PersonalAgentBubble.avatarSize)
            VStack(alignment: .leading, spacing: 4) {
                if startsRun {
                    Text(author(message.author))
                        .font(.parity(.caption, weight: .semibold, scale: scale))
                        .foregroundStyle(.secondary)
                        .padding(.leading, 2)
                }
                quote(of: message, inThread: inThread)
                if message.isDeleted || !message.text.isEmpty {
                    HStack(alignment: .bottom, spacing: 8) {
                        PersonalAgentBubbleWidth(maximum: PersonalAgentBubble.maximumWidth) {
                            Group {
                                if message.isDeleted {
                                    Text(L10n.string("Message deleted")).foregroundStyle(.secondary).italic()
                                } else {
                                    TranscriptMarkdownText(text: message.text)
                                        .font(ParityTheme.conversationFont(scale: scale))
                                        .textSelection(.enabled)
                                }
                            }
                            .padding(PersonalAgentBubble.padding)
                            .background(ParityTheme.elevated, in: PersonalAgentBubble.shape)
                            .overlay {
                                PersonalAgentBubble.shape.strokeBorder(ParityTheme.separator, lineWidth: 1).allowsHitTesting(false)
                            }
                        }
                        .layoutPriority(1)
                        if let sentAt = message.createdAt { PersonalAgentBubbleTime(date: sentAt) }
                        Spacer(minLength: 0)
                    }
                }
                images(of: message)
                attachments(of: message)
                requests(in: message)
                unsupportedLink(message)
                replyIndicator(of: message, inThread: inThread)
                messageActions(message, inThread: inThread)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(RevealsActionsOnHover())
        .accessibilityElement(children: .contain)
    }

    private var showsWaitingQuestion: Bool {
        let id = conversation.optionReply.pending?.replyToMessageID
        return conversation.visibleMessages.contains {
            $0.id == id && !$0.isDeleted && $0.author == .agent && DotsOptionPicker(metadata: $0.metadata) != nil
        }
    }

    @ViewBuilder
    private func requests(in message: PersonalAgentMessage) -> some View {
        if !message.isDeleted, message.author == .agent {
            if let item = conversation.requests[message.id] {
                PersonalAgentRequestCard(item: item, actions: requestActions,
                                         openWeb: agent.capabilities.contains(.originalApp)
                                             ? DotsLinks.web(for: agent).map { page in { openWeb(page) } } : nil)
            }
            if let option = optionState(of: message) {
                PersonalAgentOptionQuestion(messageID: message.id, picker: option.picker, chosen: option.chosen,
                    isAnswered: option.isAnswered, reply: conversation.optionReply, actions: requestActions)
            }
        }
    }

    private func optionState(of message: PersonalAgentMessage)
        -> (picker: DotsOptionPicker, chosen: Int?, isAnswered: Bool)? {
        guard let picker = DotsOptionPicker(metadata: message.metadata) else { return nil }
        let replies = conversation.visibleMessages.filter {
            !$0.isDeleted && $0.replyToMessageID == message.id && DotsOptionPicker.selection($0.metadata) != nil
        } + conversation.replies.optionAnswers(to: message.id)
        let chosen = picker.selected.flatMap { $0 >= 0 ? $0 : nil } ?? replies.last.flatMap { DotsOptionPicker.selection($0.metadata) }
        return (picker, chosen, picker.selected != nil || !replies.isEmpty)
    }

    private func replyRowInputs(_ message: PersonalAgentMessage, startsRun: Bool) -> PersonalAgentReplyRowInputs {
        let option = message.isDeleted || message.author != .agent ? nil : optionState(of: message)
        return .init(message: message, startsRun: startsRun,
                     request: conversation.requests[message.id].map(ObjectIdentifier.init),
                     optionChosen: option?.chosen, optionAnswered: option?.isAnswered ?? false)
    }

    @ViewBuilder
    private func images(of message: PersonalAgentMessage) -> some View {
        let pictures = message.isDeleted ? [] : message.attachments.filter(\.isImage)
        if !pictures.isEmpty {
            PersonalAgentImageAttachments(images: pictures, isPerson: message.author == .person, loader: images,
                                          isOpening: isLoadingAttachment, open: open)
        }
    }

    @ViewBuilder
    private func attachments(of message: PersonalAgentMessage) -> some View {
        let files = message.attachments.filter { !$0.isImage }
        if !message.isDeleted, !files.isEmpty {
            let trailing = message.author == .person
            VStack(alignment: trailing ? .trailing : .leading, spacing: 4) {
                ForEach(Array(files.enumerated()), id: \.offset) { _, attachment in
                    if attachment.opensHere {
                        PersonalAgentChip(title: attachment.name, systemName: SessionRailOutputsCard.symbol(
                            URL(filePath: attachment.name.isEmpty ? "file" : attachment.name)), isFile: true,
                                          alignsTrailing: trailing) { open(attachment) }
                            .disabled(isLoadingAttachment)
                    } else if let url = attachment.url {
                        PersonalAgentChip(title: attachment.name, systemName: "link", isFile: true,
                                          alignsTrailing: trailing) { openWeb(url) }
                            .help(url.absoluteString)
                    } else {
                        PersonalAgentChip(title: attachment.name, systemName: "paperclip", isFile: true,
                                          alignsTrailing: trailing, action: nil)
                            .help(L10n.string("This attachment cannot be opened here yet."))
                    }
                }
            }
        }
    }

    private func author(_ value: PersonalAgentMessage.Author) -> String {
        switch value {
        case .person: L10n.string("You")
        case .agent: agent.name
        case let .other(name): name
        case .unknown: L10n.string("Unknown sender")
        }
    }
}

struct PersonalAgentDetailsPanel: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    static let width: CGFloat = SessionRailPlacement.width

    let agent: PersonalAgent
    let avatar: Data?
    var sheet: PersonalAgentSpriteSheet?
    var live: PersonalAgentCenter?
    let accountTitle: String?
    let details: PersonalAgentDetails?
    let isLoadingAttachment: Bool
    let outputActions: PersonalAgentOutputActions
    var outputFailure: PersonalAgentOutputFailure? = nil
    let retry: () -> Void
    let loadMoreActivity: () -> Void
    var openedActivityID: String? = nil
    var openActivity: (String) -> Void = { _ in }
    var startThreads: () -> Void = {}
    var openThread: (String) -> Void = { _ in }
    var close: (() -> Void)? = nil
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: SessionRailPlacement.cardSpacing) {
                profile
                if agent.capabilities.contains(.cloudActivity) {
                    section(L10n.string("Activity")) { activity }
                }
                if agent.capabilities.contains(.threads), let threads = details?.threads {
                    spawnedTasks(threads)
                }
                if agent.capabilities.contains(.schedules) {
                    section(L10n.string("Scheduled")) { schedules }
                }
                if agent.capabilities.contains(.computers), agent.rootThreadID != nil {
                    section(L10n.string("Computers")) { computers }
                }
                if agent.capabilities.contains(.memoryFiles) {
                    section(L10n.string("Memory")) {
                        state(details?.memory, empty: "", isEmpty: { _ in false }) { files in
                            if let details, let live {
                                PersonalAgentMemoryEditor(files: files, details: details, center: live)
                                    .id(agent.id)
                            }
                        }
                    }
                }
                if agent.capabilities.contains(.attachments), let outputs = details?.outputs {
                    section(L10n.string("Outputs")) {
                        PersonalAgentOutputsList(outputs: outputs, isOpening: isLoadingAttachment, actions: outputActions,
                                                 openFailure: outputFailure)
                    }
                }
            }
            .font(.parity(.caption, scale: scale))
            .frame(width: Self.width - (isRaised ? ParitySpace.s12 : ParitySpace.s4) - ParitySpace.s12, alignment: .leading)
            .padding(.top, ParitySpace.s12)
            .padding(.bottom, ParitySpace.s16)
            .padding(.leading, isRaised ? ParitySpace.s12 : ParitySpace.s4)
            .padding(.trailing, ParitySpace.s12)
            .task(id: details?.threads.map(ObjectIdentifier.init)) { startThreads() }
        }
        .scrollIndicators(.automatic)
        .frame(width: Self.width)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(isRaised ? ParityTheme.elevated : ParityTheme.canvas)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.string("Details"))
    }

    private var isRaised: Bool { close != nil }

    private var profile: some View {
        HStack(spacing: ParitySpace.s12) {
            PersonalAgentLiveAvatar(live: live, agent: agent, data: avatar, sheet: sheet, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(agent.name).font(.parity(.control, weight: .semibold, scale: scale)).lineLimit(1)
                if let accountTitle {
                    Text(accountTitle).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                PersonalAgentLivePause(live: live, agent: agent)
            }
            Spacer(minLength: 0)
            if let close {
                ParityHeaderButton(systemName: "xmark", help: L10n.string("Hide details"), action: close)
                    .accessibilityLabel(L10n.string("Hide details"))
                    .frame(maxHeight: .infinity, alignment: .top)
            }
        }
        .padding(.horizontal, ParitySpace.s12)
        .padding(.vertical, ParitySpace.s12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ParityTheme.canvas, in: RoundedRectangle(cornerRadius: ParityRadius.row))
        .overlay { RoundedRectangle(cornerRadius: ParityRadius.row).stroke(ParityTheme.separator) }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.parity(.caption, weight: .semibold, scale: scale))
                .lineLimit(1)
                .padding(.horizontal, ParitySpace.s12)
                .frame(height: 34 * scale)
                .accessibilityAddTraits(.isHeader)
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, ParitySpace.s12)
                .padding(.bottom, ParitySpace.s12)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ParityTheme.canvas, in: RoundedRectangle(cornerRadius: ParityRadius.row))
        .overlay { RoundedRectangle(cornerRadius: ParityRadius.row).stroke(ParityTheme.separator) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    @ViewBuilder
    private func state<Value: Equatable, Rows: View>(_ part: PersonalAgentDetails.Part<Value>?, empty: String,
                                                     isEmpty: (Value) -> Bool,
                                                     @ViewBuilder rows: (Value) -> Rows) -> some View {
        switch part ?? .loading {
        case .loading:
            ProgressView().controlSize(.small)
        case let .failed(failure):
            HStack(spacing: 6) {
                Text(L10n.string("Could not load this.")).foregroundStyle(.secondary).help(failure.message)
                PersonalAgentTextButton(title: L10n.string("Try again"), action: retry)
            }
        case let .loaded(value):
            if isEmpty(value) { Text(empty).foregroundStyle(.secondary) } else { rows(value) }
        }
    }

    private var activity: some View {
        state(details?.activity, empty: L10n.string("No activity yet"), isEmpty: \.isEmpty) { items in
            VStack(alignment: .leading, spacing: 2) {
                ForEach(items) { item in
                    Button { openActivity(item.id) } label: {
                        SessionRailRow(systemName: Self.symbol(item), title: item.title) {
                            if let date = item.updatedAt {
                                Text(date.formatted(.relative(presentation: .named, unitsStyle: .abbreviated)))
                                    .font(.yardlet(.caption, scale: interfaceScale)).foregroundStyle(.tertiary).lineLimit(1)
                            }
                        }
                        .padding(.horizontal, 6)
                        .contentShape(Rectangle())
                        .background(item.id == openedActivityID ? ParityTheme.selectedFill : .clear,
                                    in: RoundedRectangle(cornerRadius: ParityRadius.row))
                        .padding(.horizontal, -6)
                    }
                    .buttonStyle(.plain).parityPointer()
                    .help(item.preview ?? item.title)
                    .accessibilityLabel(item.title)
                    .accessibilityValue(Self.statusText(item))
                    .accessibilityAddTraits(item.id == openedActivityID ? .isSelected : [])
                }
                if details?.activityCursor != nil {
                    PersonalAgentTextButton(title: L10n.string("Show more"), action: loadMoreActivity)
                        .disabled(details?.isLoadingMoreActivity == true)
                        .padding(.top, 2)
                }
            }
        }
    }

    @ViewBuilder
    private func spawnedTasks(_ list: PersonalAgentThreadList) -> some View {
        switch list.state {
        case .loading:
            EmptyView()
        case .failed:
            section(L10n.string("Codex tasks")) { state(list.state, empty: "", isEmpty: { _ in false }) { _ in EmptyView() } }
        case .loaded:
            let tasks = list.tasks
            if !tasks.isEmpty {
                section(L10n.string("Codex tasks")) {
                    SessionRailLimitedList(items: tasks, limit: 5) { thread in spawnedTaskRow(thread) }
                }
            }
        }
    }

    private func spawnedTaskRow(_ thread: PersonalAgentThread) -> some View {
        let activity = thread.activity
        let place = PersonalAgentThreadPlace(thread, computers: details?.computers.value)
        let opened = thread.id == openedActivityID
        return Button { openThread(thread.id) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: Self.symbol(activity))
                    .foregroundStyle(.secondary).frame(width: 16).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(thread.displayTitle).lineLimit(1).truncationMode(.tail)
                    if let place {
                        Text(place.text).font(.yardlet(.caption, scale: interfaceScale)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                }
                Spacer(minLength: 4)
                if let date = activity.updatedAt {
                    Text(date.formatted(.relative(presentation: .named, unitsStyle: .abbreviated)))
                        .font(.yardlet(.caption, scale: interfaceScale)).foregroundStyle(.tertiary).lineLimit(1)
                }
            }
            .frame(minHeight: 28)
            .padding(.horizontal, 6)
            .contentShape(Rectangle())
            .background(opened ? ParityTheme.selectedFill : .clear, in: RoundedRectangle(cornerRadius: ParityRadius.row))
            .padding(.horizontal, -6)
        }
        .buttonStyle(.plain).parityPointer()
        .help(thread.preview ?? thread.displayTitle)
        .accessibilityLabel(thread.displayTitle)
        .accessibilityValue([place?.text, Self.statusText(activity)].compactMap { $0?.isEmpty == false ? $0 : nil }
            .joined(separator: ", "))
        .accessibilityAddTraits(opened ? .isSelected : [])
    }

    private var schedules: some View {
        state(details?.schedules, empty: L10n.string("No scheduled tasks."), isEmpty: \.isEmpty) { items in
            VStack(alignment: .leading, spacing: 6) {
                ForEach(items.filter { $0.kind == .heartbeat }) { heartbeatRow($0) }
                let jobs = items.filter { $0.kind == .scheduled }
                if !jobs.isEmpty {
                    SessionRailLimitedList(items: jobs, limit: 5) { scheduleRow($0) }
                }
            }
        }
    }

    private func heartbeatRow(_ item: PersonalAgentSchedule) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            SessionRailRow(systemName: "heart", title: item.title ?? L10n.string("Heartbeat")) {
                Text(item.isEnabled == false ? L10n.string("Paused") : Self.every(item.interval))
                    .font(.yardlet(.caption, scale: interfaceScale)).foregroundStyle(.tertiary)
            }
            scheduleNote(L10n.string("Heartbeat · checks in this conversation when it's idle"), systemName: nil)
        }
        .accessibilityElement(children: .combine)
    }

    private func scheduleRow(_ item: PersonalAgentSchedule) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            SessionRailRow(systemName: "clock", title: item.title ?? L10n.string("Scheduled task")) {
                if item.isEnabled == false {
                    Text(L10n.string("Off")).font(.yardlet(.caption, scale: interfaceScale)).foregroundStyle(.tertiary)
                } else if let timing = item.timing {
                    Text(timing).font(.yardlet(.caption, scale: interfaceScale)).foregroundStyle(.tertiary).lineLimit(1)
                }
            }
            if let model = item.model {
                scheduleNote(L10n.format("Runs on its own with %@", model), systemName: "pin")
            }
            if let reason = item.blockedReason {
                Label {
                    Text(reason.isEmpty ? L10n.string("Setup needed. It won't run until its setup is fixed.")
                         : L10n.format("Setup needed: %@", reason))
                        .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                } icon: { Image(systemName: "exclamationmark.triangle.fill") }
                    .font(.yardlet(.caption, scale: interfaceScale))
                    .foregroundStyle(.orange)
                    .padding(.leading, 24 * interfaceScale)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func scheduleNote(_ text: String, systemName: String?) -> some View {
        HStack(spacing: 4) {
            if let systemName { Image(systemName: systemName).accessibilityHidden(true) }
            Text(text).lineLimit(1).truncationMode(.middle)
        }
        .font(.yardlet(.caption, scale: interfaceScale))
        .foregroundStyle(.secondary)
        .padding(.leading, 24 * interfaceScale)
    }

    static func every(_ interval: TimeInterval?) -> String {
        guard let interval, interval.isFinite, interval > 0 else { return L10n.string("On") }
        let minutes = Int((interval / 60).rounded())
        if minutes >= 60, minutes % 60 == 0 { return L10n.format("Every %lld h", Int64(minutes / 60)) }
        return L10n.format("Every %lld min", Int64(max(1, minutes)))
    }

    private var computers: some View {
        state(details?.computers, empty: L10n.string("No computers"), isEmpty: \.isEmpty) { items in
            VStack(alignment: .leading, spacing: 4) {
                ForEach(items) { computer in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: computer.isCloud ? "cloud" : "desktopcomputer")
                            .foregroundStyle(.secondary).frame(width: 16).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(computer.name).lineLimit(1).truncationMode(.middle)
                            if let status = Self.statusText(computer) {
                                Text(status).font(.yardlet(.caption, scale: interfaceScale)).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }
                    .frame(minHeight: 24)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    static func symbol(_ item: PersonalAgentActivity) -> String {
        switch (item.status, item.outcome) {
        case (.running, _): "circle.dotted"
        case (_, .succeeded): "checkmark.circle"
        case (_, .failed): "xmark.circle"
        case (_, .interrupted): "pause.circle"
        default: "circle"
        }
    }

    static func statusText(_ item: PersonalAgentActivity) -> String {
        switch (item.status, item.outcome) {
        case (.running, _): L10n.string("Running")
        case (_, .succeeded): L10n.string("Completed")
        case (_, .failed): L10n.string("Failed")
        case (_, .interrupted): L10n.string("Interrupted")
        default: ""
        }
    }

    static func statusText(_ computer: PersonalAgentComputer) -> String? {
        switch computer.availability {
        case .connected: L10n.string("Connected")
        case .disconnected: L10n.string("Not connected")
        case .offline: L10n.string("Offline")
        case .unknown: computer.isAttached ? L10n.string("Allowed for this dot") : nil
        }
    }
}

struct PersonalAgentComposerFiles {
    var target: () -> PersonalAgentFileTarget? = { nil }
    var attach: ([PersonalAgentFileSource], PersonalAgentFileTarget) -> Void = { _, _ in }
    var attachImage: (@escaping @Sendable () -> Data?, PersonalAgentFileTarget) -> Void = { _, _ in }
    var retry: () -> Void = {}
    var remove: (UUID) -> Void = { _ in }
}

private struct PersonalAgentComposer: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Bindable var draft: PersonalAgentDraft
    var agentName = ""
    let send: () -> Void
    var files = PersonalAgentComposerFiles()
    var allowsFiles = true
    var focusRequest: String? = nil
    var replyKeys: PersonalAgentReplyKeys? = nil
    var onEscape: () -> Void = {}
    var stops: PersonalAgentCenter? = nil
    @AppStorage(SendShortcut.preferenceKey) private var sendShortcut = SendShortcut.return
    @FocusState private var focused: Bool
    @State private var confirmsEditing = false
    @State private var confirmsRecovery = false

    private var hasMessage: Bool {
        !draft.editor.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !draft.files.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if draft.storageFailed {
                PersonalAgentNotice(text: draft.needsRecovery
                                    ? L10n.string("The saved draft could not be read. Keep it as a backup to start a new draft.")
                                    : PersonalAgentFailure.draftStorage.message) {
                    if draft.needsRecovery {
                        Button(L10n.string("Start a new draft")) { confirmsRecovery = true }
                    } else {
                        Button(L10n.string("Try again")) { draft.save() }
                    }
                }
            } else if let failure = draft.failure {
                PersonalAgentNotice(text: failure.message) {
                    if draft.pending != nil, !draft.isSending {
                        Button(L10n.string("Edit message")) { confirmsEditing = true }
                        Button(L10n.string("Retry message"), action: submit)
                    } else if failure == .attachmentsIncomplete, draft.hasFailedUploads, allowsFiles {
                        Button(L10n.string("Retry upload"), action: files.retry)
                    }
                }
            } else if draft.waitsForUploads {
                PersonalAgentNotice(text: L10n.string("Sending when the files finish uploading…"), isWorking: true)
            } else if let failure = draft.files.lazy.compactMap(\.failure).first, draft.pending == nil {
                PersonalAgentNotice(text: failure.message) {
                    if allowsFiles { Button(L10n.string("Retry upload"), action: files.retry) }
                }
            }
            ComposerEditor(draft: draft.editor, placeholder: agentName.isEmpty ? L10n.string("Message your personal agent…")
                                                                   : L10n.format("Message %@…", agentName),
                accessibilityHint: (sendShortcut.sendKeyName.isEmpty ? nil : L10n.format("Press %@ to send", sendShortcut.sendKeyName)), metrics: .task(),
                input: nil, onExternalInput: externalInput, mentionRoots: [], commands: nil,
                isCommandMenuOpen: false, isMenuOpen: false, showsChips: !draft.files.isEmpty,
                isFocused: $focused, onSubmit: submit, onEscape: onEscape) {
                    EmptyView()
                } chips: {
                    ForEach(draft.files) { file in
                        PersonalAgentFileChip(file: file) { files.remove(file.id) }
                    }
                } footer: {
                    HStack {
                        ParityIconButton(systemName: "plus", help: L10n.string("Add files or photos"), action: chooseFiles)
                            .accessibilityLabel(L10n.string("Add files or photos"))
                            .disabled(!allowsFiles || draft.files.count >= PersonalAgentFileRules.maximumCount)
                        Spacer()
                        if let stops { PersonalAgentStopButton(center: stops) }
                        if draft.isSending { ProgressView().controlSize(.small) }
                        if draft.pending == nil {
                            ParityIconButton(systemName: "arrow.up", help: L10n.string("Send"), isProminent: true,
                                             action: submit)
                                .accessibilityLabel(L10n.string("Send message"))
                                .disabled(draft.isSending || draft.isAddingFiles || draft.storageFailed || !hasMessage)
                        }
                        else { Color.clear.frame(width: 28, height: 28) }
                    }
                    .padding(.leading, 10).padding(.trailing, 9).padding(.bottom, 9)
                }
                .disabled(draft.isSending || draft.pending != nil)
                .shadow(color: .black.opacity(0.05), radius: 10, y: 3)
        }
        .background(PersonalAgentComposerFocus(request: focusRequest, keys: replyKeys).accessibilityHidden(true))
        .onChange(of: focusRequest) { _, request in
            if request != nil, !focused { focused = true }
        }
        .alert(L10n.string("Return to editing?"), isPresented: $confirmsEditing) {
            Button(L10n.string("Cancel"), role: .cancel) { }
            Button(L10n.string("Edit message")) { if draft.resumeEditing() { focused = true } }
        } message: {
            Text(L10n.string("The earlier message may already have arrived. Check the conversation before sending it again. Your text will stay here."))
        }
        .alert(L10n.string("Start a new draft?"), isPresented: $confirmsRecovery) {
            Button(L10n.string("Cancel"), role: .cancel) { }
            Button(L10n.string("Start a new draft")) { if draft.recoverStorage() { focused = true } }
        } message: {
            Text(L10n.string("The unreadable draft will be kept as a backup. The text currently in this editor will become the new draft."))
        }
    }

    private var externalInput: ((ComposerExternalInput) -> Void)? {
        guard allowsFiles else { return nil }
        return { receive($0) }
    }

    private func receive(_ input: ComposerExternalInput) {
        guard draft.pending == nil, !draft.isSending, let target = files.target() else { return }
        switch input {
        case let .files(urls):
            files.attach(urls.map(PersonalAgentFileTypes.source), target)
        case let .image(data, type):
            files.attachImage({ ComposerExternalInput.pngData(data, type: type) }, target)
        }
    }

    private func chooseFiles() {
        guard let target = files.target() else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = L10n.string("Add")
        guard panel.runModal() == .OK else { return }
        files.attach(panel.urls.map(PersonalAgentFileTypes.source), target)
    }

    private func submit() {
        guard !draft.isSending, !draft.isAddingFiles, !draft.storageFailed, hasMessage || draft.pending != nil else { return }
        send()
    }
}

private struct PersonalAgentFileChip: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let file: PersonalAgentDraftFile
    let onRemove: () -> Void

    var body: some View {
        Group {
            if file.isImage {
                ComposerImageChip(url: file.copy, name: file.shownName, onRemove: onRemove)
                    .overlay {
                        if file.isInProgress {
                            ZStack {
                                RoundedRectangle(cornerRadius: 8).fill(.black.opacity(0.35))
                                ProgressView().controlSize(.small).tint(.white)
                            }
                            .allowsHitTesting(false)
                        }
                    }
                    .overlay(alignment: .bottomLeading) {
                        if file.failure != nil {
                            Image(systemName: "exclamationmark.circle.fill")
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, .red)
                                .font(.system(size: 13 * interfaceScale))
                                .padding(3)
                                .allowsHitTesting(false)
                        }
                    }
            } else {
                HStack(spacing: 4) {
                    if file.isInProgress { ProgressView().controlSize(.mini) }
                    else if file.failure != nil {
                        Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red)
                    } else {
                        Image(systemName: "doc")
                    }
                    Text(file.shownName).lineLimit(1).truncationMode(.middle).frame(maxWidth: 180)
                    Button(action: onRemove) {
                        Image(systemName: "xmark").font(.system(size: 8 * interfaceScale, weight: .bold))
                    }
                    .buttonStyle(.plain)
                    .parityPointer()
                    .accessibilityLabel(L10n.string("Remove attachment"))
                    .help(L10n.string("Remove attachment"))
                }
                .font(.yardlet(.caption2, scale: interfaceScale))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7)
                .frame(height: 24 * interfaceScale)
                .background(ParityTheme.subtleFill, in: Capsule())
            }
        }
        .help(status.map { file.shownName + " · " + $0 } ?? file.shownName)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(status.map { file.shownName + ", " + $0 } ?? file.shownName)
    }

    private var status: String? {
        switch file.state {
        case .queued, .uploading: L10n.string("Uploading")
        case .uploaded: nil
        case let .failed(failure): failure == .uploadInterrupted ? L10n.string("Not uploaded") : L10n.string("Upload failed")
        }
    }
}

enum PersonalAgentBubble {
    static let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
    static let padding = EdgeInsets(top: 8, leading: 13, bottom: 8, trailing: 13)
    static let maximumWidth: CGFloat = 520
    static let avatarSize: CGFloat = 28
}

struct PersonalAgentBubbleWidth: Layout {
    let maximum: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let width = self.width(for: proposal, child: child)
        return child.sizeThatFits(ProposedViewSize(width: width, height: nil))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let child = subviews.first else { return }
        child.place(at: bounds.origin, anchor: .topLeading,
                    proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }

    private func width(for proposal: ProposedViewSize, child: LayoutSubview) -> CGFloat {
        let available = min(proposal.width ?? maximum, maximum)
        let ideal = child.sizeThatFits(.unspecified).width
        return ideal.isFinite ? min(ideal.rounded(.up) + 1, available) : available
    }
}

struct PersonalAgentBubbleTime: View {
    let date: Date
    var alignsTrailing = false
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        ZStack(alignment: alignsTrailing ? .bottomTrailing : .bottomLeading) {
            Text(ConversationMessageTime.text(for: date))
                .font(.yardlet(.caption, scale: scale))
                .monospacedDigit()
                .lineLimit(1)
                .hidden()
                .accessibilityHidden(true)
            ConversationMessageTime(date: date)
        }
        .fixedSize()
        .padding(.bottom, 2)
    }
}

struct PersonalAgentHeaderChrome {
    let height: CGFloat
    var isTitleBar = false
    let wrap: @MainActor (AnyView) -> AnyView
}

private struct PersonalAgentHeaderChromeKey: EnvironmentKey {
    static var defaultValue: PersonalAgentHeaderChrome? { nil }
}

extension EnvironmentValues {
    var personalAgentHeaderChrome: PersonalAgentHeaderChrome? {
        get { self[PersonalAgentHeaderChromeKey.self] }
        set { self[PersonalAgentHeaderChromeKey.self] = newValue }
    }
}

struct PersonalAgentHeaderGap: View {
    @Environment(\.personalAgentHeaderChrome) private var chrome

    var body: some View {
        if chrome?.isTitleBar == true {
            WindowDragRegion().frame(minWidth: 8, maxWidth: .infinity)
        } else {
            Spacer(minLength: 8)
        }
    }
}

struct PersonalAgentHeader<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @Environment(\.personalAgentHeaderChrome) private var chrome

    var body: some View {
        VStack(spacing: 0) {
            if let chrome {
                chrome.wrap(AnyView(row.environment(\.parityHeaderControls, true)))
                    .frame(height: chrome.height)
            } else {
                row.padding(.leading, 16).padding(.trailing, 8)
                    .frame(height: PersonalAgentConversationView.headerHeight)
                    .environment(\.parityHeaderControls, true)
            }
            Rectangle().fill(ParityTheme.separator).frame(height: 1)
        }
        .accessibilityElement(children: .contain)
    }

    private var row: some View {
        HStack(spacing: 8) { content() }
    }
}

struct PersonalAgentTabAvatar: View {
    let center: PersonalAgentCenter
    let identity: PersonalAgentIdentity

    var body: some View {
        if let agent = center.agents.first(where: { $0.id == identity }) {
            PersonalAgentAvatarView(name: agent.name, data: center.avatar(for: agent), sheet: center.spriteSheet(for: agent),
                                    plays: false, size: 16)
        } else {
            Image(systemName: "circle.dotted").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
        }
    }
}
