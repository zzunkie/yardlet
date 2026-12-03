import SwiftUI
import YardletRemote

/// Which tab the browser screen opens on: the one named (a handoff's), or nil for the one that waits, else the front one.
struct BrowserTarget: Identifiable, Equatable {
    let id = UUID()
    let tabID: String?
}

/// Opens the task's browser tab screen on the tab named, or on the one that waits when nil (§15.25).
struct OpenBrowserTab: Equatable {
    let open: (String?) -> Void

    func callAsFunction(_ tabID: String?) { open(tabID) }

    /// The conversation's own action, whichever closure carries it: a new one draws nothing again.
    static func == (lhs: OpenBrowserTab, rhs: OpenBrowserTab) -> Bool { true }
}

extension EnvironmentValues {
    /// Nil where the Mac shows no tabs to the phone.
    @Entry var openBrowserTab: OpenBrowserTab?
}

/// A task's browser tab on the phone (docs/REMOTE_PROTOCOL.md §15.25), over its conversation: the tab's title and site
/// (which takes a new address where the Mac allows it, §15.30), the bars the Mac's panel shows above the page (the
/// handoff, a site's permission prompt, what waits on the Mac), the picture of the page, and under it Back, Forward,
/// Reload, the keyboard and a menu with Drag mode. The keyboard comes up when a text field on the page takes focus and
/// goes down when it loses it, as a phone's browser does (§15.25 `editableField`); the keyboard button opens and
/// closes it by hand. The tab is watched only while this screen shows, and its picture is hidden from the app
/// switcher.
struct BrowserView: View {
    let session: HostSession
    let taskID: String
    let tabID: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.displayScale) private var displayScale
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var typing = TabTyping()
    @State private var isShowingTabs = false
    @State private var isEditingAddress = false
    @State private var address = ""
    @FocusState private var isAddressFocused: Bool
    @State private var isDragging = false
    /// The keyboard is up for the typing field.
    @State private var isTyping = false
    @State private var isAnswering = false
    @State private var barHeight: CGFloat = 0
    @State private var pageBottom: CGFloat = 0
    @State private var barTop: CGFloat = 0

    private var browser: TaskBrowser { session.browser }
    private var tab: RemoteBrowserTab? { browser.watchedTab }
    private var isEnabled: Bool { session.isConnected && tab != nil }
    /// The page's focused field is a password field, by either word the Mac sends.
    private var isPasswordField: Bool { tab?.passwordField == true || tab?.inputMode == "password" }
    /// On a phone turned on its side a bar's buttons sit beside its words.
    private var isWide: Bool { verticalSizeClass == .compact }
    /// The Mac shows no tabs to the phone, or the task is gone: back to the conversation.
    private var leaves: Bool { session.hasSnapshot && (!browser.isOffered || session.task(taskID) == nil) }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                VStack(spacing: 0) {
                    ConnectionBanner(session: session)
                    bars
                    pageArea
                    // The bottom bar's place under the page; the keyboard lifts the bar over the page instead of
                    // resizing it.
                    Color.clear.frame(height: barHeight)
                }
                .ignoresSafeArea(.keyboard, edges: .bottom)
                bottomBar
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                        barHeight = frame.height
                        barTop = frame.minY
                    }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar { toolbar }
        }
        .onAppear { browser.show(taskID, tabID: tabID) }
        .onDisappear { browser.hide() }
        // Another tab: the field starts empty, and what it held stays with the tab it was typed into.
        .onChange(of: tab?.tabId) { typing.clear() }
        .onChange(of: tab.map(RemoteTabKeyboard.init)) { old, new in
            switch RemoteTabKeyboard.change(from: old, to: new) {
            case .raise:
                guard isEnabled, !isEditingAddress, !isShowingTabs, !browser.isAgentHolding, scenePhase == .active else { return }
                typing.beginTyping()
            case .dismiss:
                typing.endTyping()
            case nil:
                break
            }
        }
        // What the agent holds takes no typing: the keyboard goes until the person takes control.
        .onChange(of: browser.isAgentHolding) { _, held in
            if held { typing.discard() }
        }
        .onChange(of: leaves, initial: true) { _, leaves in
            if leaves { dismiss() }
        }
        .sheet(isPresented: $isShowingTabs) {
            BrowserTabsSheet(session: session) { isShowingTabs = false }
        }
    }

    // MARK: - Top

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if isEditingAddress {
            ToolbarItem(placement: .principal) {
                TextField("Search or enter address", text: $address)
                    .textFieldStyle(.roundedBorder)
                    .keyboardType(.webSearch)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .focused($isAddressFocused)
                    .task {
                        isAddressFocused = true
                        // The whole address selected, as Safari's field takes a new one.
                        try? await Task.sleep(for: .milliseconds(100))
                        UIApplication.shared.sendAction(#selector(UIResponder.selectAll(_:)), to: nil, from: nil, for: nil)
                    }
                    .onSubmit {
                        isEditingAddress = false
                        browser.openAddress(address)
                    }
                    .frame(minWidth: 220)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Cancel") { isEditingAddress = false }
            }
        } else {
            ToolbarItem(placement: .topBarLeading) {
                Button("Close") { dismiss() }
            }
            ToolbarItem(placement: .principal) {
                // Tapped, the address field where the Mac takes addresses (§15.30).
                if browser.controlsTabs && isEnabled {
                    Button {
                        typing.endTyping()
                        address = tab?.url ?? ""
                        isEditingAddress = true
                    } label: {
                        titleLines
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(Text("Opens an address in this tab"))
                } else {
                    titleLines
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    typing.endTyping()
                    isShowingTabs = true
                } label: {
                    Image(systemName: "square.on.square")
                }
                .accessibilityLabel("Tabs")
                .accessibilityValue(Text(browser.tabs.count, format: .number))
                .disabled(browser.tabs.isEmpty)
            }
        }
    }

    private var titleLines: some View {
        VStack(spacing: 1) {
            Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
            let site = tab.flatMap(Self.site)
            if site != nil || tab?.agentDriving == true {
                HStack(spacing: 6) {
                    // The agent acted on the tab just now, as the Mac panel's Agent mark says.
                    if tab?.agentDriving == true {
                        Label("Agent", systemImage: "sparkles")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(YardletPalette.link)
                    }
                    if let site {
                        Text(site).font(.caption).foregroundStyle(YardletPalette.onSurfaceVariant)
                    }
                }
                .lineLimit(1)
            }
        }
        .frame(maxWidth: 260)
        .accessibilityElement(children: .combine)
    }

    private var title: String {
        tab.map(Self.title) ?? session.task(taskID).map { $0.title.isEmpty ? String(localized: "Browser") : $0.title }
            ?? String(localized: "Browser")
    }

    /// The page's title, else its site or address.
    static func title(_ tab: RemoteBrowserTab) -> String {
        if let title = tab.title, !title.isEmpty { return title }
        return site(tab) ?? tab.url ?? String(localized: "Untitled tab")
    }

    /// The page's host, as the Mac's bars name the site.
    static func site(_ tab: RemoteBrowserTab) -> String? {
        guard let url = tab.url else { return nil }
        return URL(string: url)?.host(percentEncoded: false).flatMap { $0.isEmpty ? nil : $0 } ?? url
    }

    // MARK: - Bars

    @ViewBuilder
    private var bars: some View {
        if let tab, tab.requestId != nil {
            handoffBar(tab)
        }
        if let permission = browser.pendingPermission {
            permissionBar(permission)
        }
        if let line = waitingLine {
            Bar {
                Label(line, systemImage: "desktopcomputer")
                    .font(.subheadline)
                    .foregroundStyle(YardletPalette.onSurfaceVariant)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        if let refusal = browser.refusal {
            Bar {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(YardletPalette.Status.question)
                    Text(words(for: refusal)).font(.subheadline)
                    Spacer(minLength: 0)
                    Button {
                        browser.refusal = nil
                    } label: {
                        Image(systemName: "xmark").font(.footnote.weight(.semibold)).foregroundStyle(YardletPalette.onSurfaceVariant)
                    }
                    .accessibilityLabel("Dismiss")
                }
            }
        }
    }

    /// §15.18: the agent handed this tab to the person; its reason, Decline and Hand Back.
    private func handoffBar(_ tab: RemoteBrowserTab) -> some View {
        Bar {
            WordsAndButtons(isWide: isWide) {
                VStack(alignment: .leading, spacing: 2) {
                    Label("The agent handed this tab to you", systemImage: "hand.point.up.left")
                        .font(.subheadline.weight(.semibold))
                    if let reason = tab.reason, !reason.isEmpty {
                        Text(reason).font(.subheadline).foregroundStyle(YardletPalette.onSurfaceVariant).lineLimit(4)
                    }
                }
            } buttons: {
                Button("Decline") { answerHandoff(tab, .decline) }
                    .buttonStyle(.bordered)
                Button("Hand Back") { answerHandoff(tab, .done) }
                    .prominentButton()
            }
            .controlSize(.small)
            .disabled(isAnswering || !session.isConnected)
        }
    }

    private func answerHandoff(_ tab: RemoteBrowserTab, _ answer: RemoteHandoffAnswer) {
        guard let requestID = tab.requestId else { return }
        typing.commit()
        isAnswering = true
        Task {
            await session.perform(.answerHandoff(taskID: taskID, requestID: requestID, answer: answer))
            isAnswering = false
        }
    }

    /// A site's permission prompt on the tab, as the Mac panel's bar asks it: who asks and for what, Block, Allow, Close.
    private func permissionBar(_ permission: RemoteTabPermission) -> some View {
        Bar {
            WordsAndButtons(isWide: isWide) {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "hand.raised").foregroundStyle(YardletPalette.onSurfaceVariant)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(PermissionWords.sentence(permission, host: session.name)).font(.subheadline)
                        if let devices = PermissionWords.devices(permission.permissions) {
                            Text("Allowing it uses \(session.name)'s \(devices), not this phone's.")
                                .font(.footnote)
                                .foregroundStyle(YardletPalette.onSurfaceVariant)
                        }
                    }
                    Spacer(minLength: 0)
                    if !isWide { closePermission }
                }
            } buttons: {
                Button("Block") { browser.answerPermission(.block) }
                    .buttonStyle(.bordered)
                Button("Allow") { browser.answerPermission(.allow) }
                    .prominentButton()
                if isWide { closePermission }
            }
            .controlSize(.small)
            .disabled(!session.isConnected)
        }
    }

    private var closePermission: some View {
        Button {
            browser.answerPermission(.dismiss)
        } label: {
            Image(systemName: "xmark").font(.footnote.weight(.semibold)).foregroundStyle(YardletPalette.onSurfaceVariant)
        }
        .accessibilityLabel("Close")
    }

    /// Any other wait, and a permission prompt the phone does not answer, in a line naming the Mac (§15.19's steps that
    /// are not requests).
    private var waitingLine: String? {
        guard let tab, tab.requestId == nil, let waiting = tab.waiting, waiting != "handoff" else { return nil }
        if waiting == "permission", tab.permission != nil, browser.answersPermissions { return nil }
        let site = Self.site(tab) ?? String(localized: "This page")
        let what: String = switch waiting {
        case "passkey": String(localized: "\(site) asks for a passkey")
        case "signIn": String(localized: "\(site) asks you to sign in")
        case "permission": String(localized: "\(site) asks for a permission")
        case "externalApp": String(localized: "\(site) asks to open another app")
        case "javaScriptDialog": String(localized: "\(site) is waiting for an answer to its dialog")
        case "fileChooser": String(localized: "\(site) is waiting for you to choose a file")
        default: String(localized: "\(site) is waiting for you")
        }
        return String(localized: "\(what). Answer it on \(session.name).")
    }

    private func words(for refusal: TaskBrowser.Refusal) -> String {
        switch refusal {
        case .fileOutside: String(localized: "Files outside this task's folders open only on \(session.name).")
        case .permissionGone: String(localized: "This permission request is no longer open.")
        case let .refused(error): Self.words(for: error, host: session.name)
        }
    }

    /// The Mac panel's words for a refusal of input, by its code, and the session's for the rest (§8).
    static func words(for error: RemoteError?, host: String) -> String {
        if error?.reason != nil { return HostSession.message(for: error, host: host) }
        return switch error?.code {
        case .notAllowed?: String(localized: "A window or dialog over this page waits on \(host).")
        case .notFound?: String(localized: "This tab is closed.")
        case .rateLimited?, .busy?: HostSession.message(for: error, host: host)
        default: String(localized: "The page didn't take that.")
        }
    }

    // MARK: - Page

    private var pageArea: some View {
        ZStack {
            if browser.isUnavailable {
                ContentUnavailableView("\(session.name) can't open its browser right now.", systemImage: "globe")
            } else if browser.isListed && browser.tabs.isEmpty {
                ContentUnavailableView("No browser tabs", systemImage: "globe",
                                       description: Text("This task's browser tabs on \(session.name) show here."))
            } else if tab?.url == "file://" {
                ContentUnavailableView("This page shows only on \(session.name).", systemImage: "doc",
                                       description: Text("It is a file outside this task's folders."))
            } else {
                // Hidden from the app switcher's picture of the app.
                let picture = scenePhase == .active ? browser.picture.flatMap { $0.tabID == browser.tabID ? $0 : nil } : nil
                TabPage(tabID: browser.tabID, picture: picture, isDragging: isDragging, covered: max(0, pageBottom - barTop),
                        label: String(localized: "Browser page on \(session.name)"),
                        tap: { x, y, count in
                            // What the keyboard composed goes before the tap moves the page's focus.
                            typing.commit()
                            browser.input(.click(x: x, y: y, clickCount: count > 1 ? count : nil))
                        },
                        scroll: { x, y, deltaX, deltaY in browser.scroll(x: x, y: y, deltaX: deltaX, deltaY: deltaY) },
                        mouse: { action, x, y in browser.input(RemoteTabInput(kind: .mouse, x: x, y: y, action: action)) })
                if browser.picture == nil && scenePhase == .active {
                    ProgressView()
                }
                // The page keeps the phone's taps, scrolling and typing out while the agent holds the tab
                // (`TaskBrowser.input`).
                if browser.isAgentHolding {
                    AgentHoldOverlay(heldPresses: browser.heldPresses, covered: max(0, pageBottom - barTop)) {
                        browser.takeControl()
                    }
                    .disabled(!session.isConnected)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(YardletPalette.surfaceContainerLow)
        .overlay(alignment: .top) { CommandErrorBanner(session: session).padding(.top, 8) }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
            pageBottom = frame.maxY
            if let size = TaskBrowser.Size(width: frame.width, height: frame.height, scale: displayScale) {
                browser.setSize(size)
            }
        }
    }

    // MARK: - Bottom

    private var bottomBar: some View {
        VStack(spacing: 0) {
            if isDragging {
                dragModeBar
            }
            Divider()
            HStack(spacing: 4) {
                Button {
                    browser.input(RemoteTabInput(kind: .navigate, action: "back"))
                } label: {
                    Image(systemName: "chevron.left").frame(width: 40, height: 40)
                }
                .accessibilityLabel("Back")
                .disabled(tab?.canGoBack != true)
                Button {
                    browser.input(RemoteTabInput(kind: .navigate, action: "forward"))
                } label: {
                    Image(systemName: "chevron.right").frame(width: 40, height: 40)
                }
                .accessibilityLabel("Forward")
                .disabled(tab?.canGoForward != true)
                Button {
                    browser.input(RemoteTabInput(kind: .navigate, action: "reload"))
                } label: {
                    Image(systemName: "arrow.clockwise").frame(width: 40, height: 40)
                }
                .accessibilityLabel("Reload")
                Spacer(minLength: 8)
                if isTyping && isPasswordField {
                    // What is typed goes to a password field: hidden here, and the keyboard learns nothing from it.
                    Label("Password", systemImage: "lock.fill")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(YardletPalette.onSurfaceVariant)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                }
                Button {
                    if isTyping { typing.endTyping() } else { typing.beginTyping() }
                } label: {
                    Image(systemName: isTyping ? "keyboard.chevron.compact.down" : "keyboard")
                        .frame(width: 40, height: 40)
                        .background(isTyping ? Color(.tertiarySystemFill) : .clear, in: Circle())
                }
                .accessibilityLabel(isTyping ? "Hide Keyboard" : "Show Keyboard")
                .disabled(browser.isAgentHolding)
                Menu {
                    Toggle(isOn: $isDragging) {
                        Label("Drag mode", systemImage: "hand.draw")
                    }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 40, height: 40)
                }
                .accessibilityLabel("More")
            }
            .font(.body.weight(.medium))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .disabled(!isEnabled)
        }
        .background(YardletPalette.surface)
        // The field the keyboard types into, drawn nowhere: what is typed shows on the page's picture.
        .background(alignment: .bottomLeading) {
            TabTypingField(typing: typing, isPassword: isPasswordField, inputMode: tab?.inputMode,
                           typed: { typed in
                               switch typed {
                               case let .text(text): browser.input(.text(text))
                               case .backspace: browser.input(.key("Backspace"))
                               }
                           },
                           key: { browser.input(.key($0)) },
                           editing: { isTyping = $0 })
                .frame(width: 1, height: 1)
                .opacity(0.01)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .disabled(!isEnabled || browser.isAgentHolding)
        }
    }

    /// While one finger drags on the page instead of scrolling it, a line says so, with the way out.
    private var dragModeBar: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 8) {
                Label("Drag mode", systemImage: "hand.draw")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .layoutPriority(1)
                Text("One finger drags instead of scrolling")
                    .font(.footnote)
                    .foregroundStyle(YardletPalette.onSurfaceVariant)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                Button("Done") { isDragging = false }
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .layoutPriority(1)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .background(YardletPalette.surfaceContainerLow)
    }
}

/// Over a page the agent holds on the Mac (`TaskBrowser.isAgentHolding`), as the Mac's panel lays it: a soft accent edge
/// and, at the bottom, a pill that says the agent is using the tab, with Take Control. Only the pill takes a tap; one on
/// the page under it reaches nothing and makes the pill answer briefly.
private struct AgentHoldOverlay: View {
    let heldPresses: Int
    /// The part of the page under the bottom bar or the keyboard.
    let covered: CGFloat
    let takeControl: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var isAnswering = false

    var body: some View {
        let dark = colorScheme == .dark
        ZStack(alignment: .bottom) {
            ZStack {
                Rectangle().strokeBorder(YardletPalette.link.opacity(dark ? 0.24 : 0.16), lineWidth: 6).blur(radius: 6)
                Rectangle().strokeBorder(YardletPalette.link.opacity(dark ? 0.75 : 0.6), lineWidth: 1.5)
            }
            .clipped()
            .allowsHitTesting(false)
            pill
                .padding(.horizontal, YardletMetrics.spacingMD)
                .padding(.bottom, covered + YardletMetrics.spacingLG)
        }
        .transition(.opacity)
        .task(id: heldPresses) {
            guard heldPresses > 0 else {
                isAnswering = false
                return
            }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { isAnswering = true }
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) { isAnswering = false }
        }
    }

    private var pill: some View {
        let dark = colorScheme == .dark
        let shape = Capsule(style: .continuous)
        // A narrow screen drops the words before the button would be cut.
        return ViewThatFits(in: .horizontal) {
            pillContent(showsText: true)
            pillContent(showsText: false)
        }
        .padding(.leading, YardletMetrics.spacingMD)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .background {
            shape.fill(YardletPalette.surface)
                .shadow(color: .black.opacity(dark ? 0.45 : 0.14), radius: 14, y: 6)
        }
        .overlay {
            shape.fill(YardletPalette.link.opacity(0.12)).opacity(isAnswering ? 1 : 0).allowsHitTesting(false)
        }
        .overlay {
            shape.strokeBorder(isAnswering ? YardletPalette.link.opacity(0.7) : YardletPalette.outline, lineWidth: 1)
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("The agent is using this tab"))
    }

    private func pillContent(showsText: Bool) -> some View {
        HStack(spacing: YardletMetrics.spacingSM) {
            Image(systemName: "sparkles")
                .foregroundStyle(YardletPalette.link)
                .accessibilityHidden(true)
            if showsText {
                Text("The agent is using this tab")
                    .font(.subheadline)
                    .lineLimit(1)
                    .fixedSize()
            }
            Button("Take Control", action: takeControl)
                .controlSize(.small)
                .prominentButton()
                .fixedSize()
                .accessibilityHint(Text("Use this page yourself. The agent is told you are using it."))
        }
        .fixedSize()
    }
}

/// A bar above the page, as the Mac's panel draws them: full width, a line under it.
private struct Bar<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(YardletPalette.surfaceContainerLow)
            .overlay(alignment: .bottom) { Rectangle().fill(YardletPalette.outlineVariant).frame(height: 0.5) }
    }
}

/// A bar's words and its buttons: under the words on a phone held upright, beside them on its side.
private struct WordsAndButtons<Words: View, Buttons: View>: View {
    let isWide: Bool
    @ViewBuilder let words: Words
    @ViewBuilder let buttons: Buttons

    var body: some View {
        if isWide {
            HStack(spacing: 12) {
                words.frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 8) { buttons }
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                words
                HStack(spacing: 8) { buttons }.frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }
}

/// The task's tabs in its panel's order: the one watched marked, a dot for one that waits, Close where the Mac allows it.
private struct BrowserTabsSheet: View {
    let session: HostSession
    let done: () -> Void

    private var browser: TaskBrowser { session.browser }

    var body: some View {
        NavigationStack {
            List {
                ForEach(browser.tabs, id: \.tabId) { tab in
                    Button {
                        browser.select(tab.tabId)
                        done()
                    } label: {
                        row(tab)
                    }
                    .swipeActions(edge: .trailing) {
                        if browser.controlsTabs {
                            Button("Close Tab", role: .destructive) { browser.closeTab(tab.tabId) }
                        }
                    }
                    .contextMenu {
                        if browser.controlsTabs {
                            Button("Close Tab", systemImage: "xmark", role: .destructive) { browser.closeTab(tab.tabId) }
                        }
                    }
                }
            }
            .listStyle(.plain)
            .navigationTitle("Tabs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done", action: done) }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func row(_ tab: RemoteBrowserTab) -> some View {
        let current = tab.tabId == browser.tabID
        return HStack(spacing: 12) {
            Circle()
                .fill(tab.requestId != nil || tab.waiting == "handoff" ? YardletPalette.Status.question
                      : tab.waiting != nil ? YardletPalette.Status.approval : Color.clear)
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(BrowserView.title(tab))
                    .font(.body.weight(current ? .semibold : .regular))
                    .lineLimit(1)
                if let site = BrowserView.site(tab) {
                    Text(site).font(.footnote).foregroundStyle(YardletPalette.onSurfaceVariant).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if current {
                Image(systemName: "checkmark").font(.footnote.weight(.semibold)).foregroundStyle(.tint)
            }
        }
        .foregroundStyle(.primary)
        .contentShape(Rectangle())
    }
}

/// A site's permission prompt in the Mac panel's words: Chromium's names for what it asks, and the Mac's devices it
/// would use.
enum PermissionWords {
    /// "On Mac Studio, meet.google.com wants to: Use your camera, Use your microphone".
    static func sentence(_ permission: RemoteTabPermission, host: String) -> String {
        var seen = Set<String>()
        let wants = permission.permissions.map(name).filter { seen.insert($0).inserted }.joined(separator: ", ")
        return String(localized: "On \(host), \(site(permission.origin)) wants to: \(wants)")
    }

    /// The site as the Mac's bar names it: its host and port, without the scheme.
    static func site(_ origin: String) -> String {
        guard let url = URL(string: origin), let host = url.host(percentEncoded: false), !host.isEmpty else { return origin }
        return url.port.map { "\(host):\($0)" } ?? host
    }

    /// The Mac's words for one of Chromium's names; one it does not know shows as it is.
    static func name(_ permission: String) -> String {
        switch permission {
        case "notifications": String(localized: "Show notifications")
        case "geolocation": String(localized: "Know your location")
        case "clipboard": String(localized: "See text and images copied to the clipboard")
        case "multipleDownloads": String(localized: "Download multiple files")
        case "storageAccess", "topLevelStorageAccess": String(localized: "Use cookies and site data from another site")
        case "localFonts": String(localized: "Use its fonts")
        case "windowManagement": String(localized: "Manage windows on all your displays")
        case "localNetworkAccess", "localNetwork": String(localized: "Connect to devices on your local network")
        case "loopbackNetwork": String(localized: "Connect to apps running on it")
        case "fileSystemAccess": String(localized: "Edit its files")
        case "camera", "videoCapture", "cameraPanTiltZoom": String(localized: "Use your camera")
        case "microphone", "audioCapture": String(localized: "Use your microphone")
        case "midiSysex": String(localized: "Control and reprogram your MIDI devices")
        case "idleDetection": String(localized: "Know when it is in use")
        default: permission
        }
    }

    /// The Mac's devices a prompt asks for (its camera, microphone, location) in one phrase; nil for none.
    static func devices(_ permissions: [String]) -> String? {
        var devices: [String] = []
        if permissions.contains(where: ["camera", "videoCapture", "cameraPanTiltZoom"].contains) {
            devices.append(String(localized: "camera"))
        }
        if permissions.contains(where: ["microphone", "audioCapture"].contains) {
            devices.append(String(localized: "microphone"))
        }
        if permissions.contains("geolocation") { devices.append(String(localized: "location")) }
        return devices.isEmpty ? nil : devices.formatted(.list(type: .and))
    }
}
