import SwiftUI
import YardletMobileCore
import YardletRemote

struct BrowserTarget: Identifiable, Equatable {
    let id = UUID()
    let tabID: String?
}

struct OpenBrowserTab: Equatable {
    let open: (String?) -> Void

    func callAsFunction(_ tabID: String?) { open(tabID) }

    static func == (lhs: OpenBrowserTab, rhs: OpenBrowserTab) -> Bool { true }
}

extension EnvironmentValues {
    @Entry var openBrowserTab: OpenBrowserTab?
}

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
    @State private var isTyping = false
    @State private var isAnswering = false
    @State private var barHeight: CGFloat = 0
    @State private var pageBottom: CGFloat = 0
    @State private var barTop: CGFloat = 0
    @State private var code = ""
    @FocusState private var isCodeFocused: Bool

    private var browser: TaskBrowser { session.browser }
    private var tab: RemoteBrowserTab? { browser.watchedTab }
    private var isEnabled: Bool { session.isConnected && tab != nil }
    private var isPasswordField: Bool { tab?.passwordField == true || tab?.inputMode == "password" }
    private var isWide: Bool { verticalSizeClass == .compact }
    private var leaves: Bool { session.hasSnapshot && (!browser.isOffered || session.task(taskID) == nil) }
    private var codeSite: String? { MobileHandoffCode.site(task: session.task(taskID), tab: tab, spent: browser.spentCodes) }
    private var codeHandoff: [String]? { codeSite.map { [tab?.requestId ?? "", $0] } }
    private var canSendCode: Bool {
        MobileHandoffCode.canSend(code, pageShown: browser.isPageShown, connected: session.isConnected,
                                  sending: browser.isSendingCode || isAnswering)
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                VStack(spacing: 0) {
                    ConnectionBanner(session: session)
                    bars
                    pageArea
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
        .onDisappear {
            code = ""
            isCodeFocused = false
            browser.hide()
        }
        .onChange(of: tab?.tabId) { typing.clear() }
        .onChange(of: tab.map(RemoteTabKeyboard.init)) { old, new in
            switch RemoteTabKeyboard.change(from: old, to: new) {
            case .raise:
                guard isEnabled, !isEditingAddress, !isCodeFocused, !isShowingTabs, !browser.isAgentHolding,
                      scenePhase == .active else { return }
                typing.beginTyping()
            case .dismiss:
                typing.endTyping()
            case nil:
                break
            }
        }
        .onChange(of: browser.isAgentHolding) { _, held in
            if held { typing.discard() }
        }
        .onChange(of: codeHandoff) {
            code = ""
            isCodeFocused = false
        }
        .onChange(of: isCodeFocused) { _, focused in
            if focused { typing.endTyping() }
        }
        .onChange(of: leaves, initial: true) { _, leaves in
            if leaves { dismiss() }
        }
        .sheet(isPresented: $isShowingTabs) {
            BrowserTabsSheet(session: session) { isShowingTabs = false }
        }
    }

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

    static func title(_ tab: RemoteBrowserTab) -> String {
        if let title = tab.title, !title.isEmpty { return title }
        return site(tab) ?? tab.url ?? String(localized: "Untitled tab")
    }

    static func site(_ tab: RemoteBrowserTab) -> String? {
        guard let url = tab.url else { return nil }
        return URL(string: url)?.host(percentEncoded: false).flatMap { $0.isEmpty ? nil : $0 } ?? url
    }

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
            .disabled(isAnswering || browser.isSendingCode || !session.isConnected)
        }
    }

    private func answerHandoff(_ tab: RemoteBrowserTab, _ answer: RemoteHandoffAnswer) {
        guard !isAnswering, !browser.isSendingCode, let requestID = tab.requestId else { return }
        typing.commit()
        isAnswering = true
        Task {
            await session.perform(.answerHandoff(taskID: taskID, requestID: requestID, answer: answer))
            isAnswering = false
        }
    }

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
        case .codeNotTaken: String(localized: "The code couldn't go into this page. Type it into the tab.")
        case .codeGone: String(localized: "This tab no longer takes a code from here. Type it into the tab.")
        case let .refused(error): Self.words(for: error, host: session.name)
        }
    }

    static func words(for error: RemoteError?, host: String) -> String {
        if error?.reason != nil { return HostSession.message(for: error, host: host) }
        return switch error?.code {
        case .notAllowed?: String(localized: "A window or dialog over this page waits on \(host).")
        case .notFound?: String(localized: "This tab is closed.")
        case .rateLimited?, .busy?: HostSession.message(for: error, host: host)
        default: String(localized: "The page didn't take that.")
        }
    }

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
                let picture = scenePhase == .active ? browser.picture.flatMap { $0.tabID == browser.tabID ? $0 : nil } : nil
                TabPage(tabID: browser.tabID, picture: picture, isDragging: isDragging, covered: max(0, pageBottom - barTop),
                        label: String(localized: "Browser page on \(session.name)"),
                        tap: { x, y, count in
                            typing.commit()
                            browser.input(.click(x: x, y: y, clickCount: count > 1 ? count : nil))
                        },
                        scroll: { x, y, deltaX, deltaY in browser.scroll(x: x, y: y, deltaX: deltaX, deltaY: deltaY) },
                        mouse: { action, x, y in browser.input(RemoteTabInput(kind: .mouse, x: x, y: y, action: action)) })
                if browser.picture == nil && scenePhase == .active {
                    ProgressView()
                }
                ViewportHUD(note: browser.viewportNote)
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
            browser.setGeometry(width: frame.width, height: frame.height, scale: displayScale)
        }
    }

    private var bottomBar: some View {
        VStack(spacing: 0) {
            if let codeSite {
                codeBar(codeSite)
            }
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
                    Picker(selection: Binding(get: { browser.viewportMode }, set: { browser.viewportMode = $0 })) {
                        ForEach(RemoteTabViewportMode.allCases, id: \.self) { mode in
                            Label(mode.title, systemImage: mode.systemImage).tag(mode)
                        }
                    } label: {
                        Label("Page Size", systemImage: browser.viewportMode.systemImage)
                    }
                    .pickerStyle(.menu)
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

    private func codeBar(_ site: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Verification code for \(site)", systemImage: "number")
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
            HStack(spacing: 8) {
                TextField("Code from a text or authenticator", text: $code)
                    .textContentType(.oneTimeCode)
                    .keyboardType(.asciiCapable)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.send)
                    .privacySensitive()
                    .focused($isCodeFocused)
                    .onSubmit(sendCode)
                    .onChange(of: code) { _, text in
                        if text.count > 64 { code = String(text.prefix(64)) }
                    }
                    .padding(.horizontal, 12)
                    .frame(minHeight: 40)
                    .background(YardletPalette.surfaceContainerHigh, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                Button(action: sendCode) {
                    Text("Send")
                        .opacity(browser.isSendingCode ? 0 : 1)
                        .overlay { if browser.isSendingCode { ProgressView() } }
                }
                .prominentButton()
                .disabled(!canSendCode)
            }
            if !browser.isPageShown {
                Text("You can send it once the page shows")
                    .font(.footnote)
                    .foregroundStyle(YardletPalette.onSurfaceVariant)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(YardletPalette.surfaceContainerLow)
        .overlay(alignment: .top) { Rectangle().fill(YardletPalette.outlineVariant).frame(height: 0.5) }
    }

    private func sendCode() {
        guard !isAnswering, browser.fillCode(code) else { return }
        code = ""
        isCodeFocused = false
    }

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

extension RemoteTabViewportMode {
    var title: String {
        switch self {
        case .auto: String(localized: "Auto Fit")
        case .mobile: String(localized: "Mobile")
        case .desktop: String(localized: "Desktop")
        }
    }

    var systemImage: String {
        switch self {
        case .auto: "arrow.up.left.and.arrow.down.right"
        case .mobile: "iphone"
        case .desktop: "desktopcomputer"
        }
    }
}

private struct ViewportHUD: View {
    let note: RemoteTabViewportNote?
    @State private var shown: RemoteTabViewportNote?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack {
            if let shown {
                Text(verbatim: "\(shown.width) × \(shown.height) · "
                     + (shown.mobile ? String(localized: "Mobile") : String(localized: "Desktop")))
                    .font(.footnote.weight(.semibold).monospacedDigit())
                    .padding(.horizontal, YardletMetrics.spacingMD)
                    .padding(.vertical, 6)
                    .background(.regularMaterial, in: Capsule(style: .continuous))
                    .overlay { Capsule(style: .continuous).strokeBorder(YardletPalette.outlineVariant, lineWidth: 0.5) }
                    .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
                    .transition(.opacity)
            }
        }
        .padding(.top, YardletMetrics.spacingMD)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: note, initial: true) { _, note in
            withAnimation(reduceMotion ? nil : .easeOut(duration: note == nil ? 0.25 : 0.12)) { shown = note }
        }
    }
}

private struct AgentHoldOverlay: View {
    let heldPresses: Int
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
                .buttonBorderShape(.capsule)
                .fixedSize()
                .accessibilityHint(Text("Use this page yourself. The agent is told you are using it."))
        }
        .fixedSize()
    }
}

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

enum PermissionWords {
    static func sentence(_ permission: RemoteTabPermission, host: String) -> String {
        var seen = Set<String>()
        let wants = permission.permissions.map(name).filter { seen.insert($0).inserted }.joined(separator: ", ")
        return String(localized: "On \(host), \(site(permission.origin)) wants to: \(wants)")
    }

    static func site(_ origin: String) -> String {
        guard let url = URL(string: origin), let host = url.host(percentEncoded: false), !host.isEmpty else { return origin }
        return url.port.map { "\(host):\($0)" } ?? host
    }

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
