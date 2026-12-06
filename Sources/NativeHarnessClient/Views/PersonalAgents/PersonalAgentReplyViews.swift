import AppKit
import SwiftUI

struct PersonalAgentReplyActions {
    var open: (_ messageID: String, _ target: String?) -> Void = { _, _ in }
    var close: () -> Void = {}
    var loadOlder: () -> Void = {}
    var refresh: () -> Void = {}
}

struct PersonalAgentReplyQuoteView: View {
    let quote: PersonalAgentReplyQuote
    let alignsTrailing: Bool
    let open: () -> Void
    @State private var isHovering = false
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        Button(action: open) {
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 1).fill(ParityTheme.strongSeparator).frame(width: 2)
                Image(systemName: "arrowshape.turn.up.left").font(.system(size: 10 * scale, weight: .semibold))
                    .foregroundStyle(.tertiary)
                Group {
                    switch quote {
                    case let .text(text): Text(text.replacingOccurrences(of: "\n", with: " "))
                    case .attachment: Text(L10n.string("Attachment"))
                    case .deleted: Text(L10n.string("Message deleted")).italic()
                    }
                }
                .lineLimit(1)
                .truncationMode(.tail)
            }
            .font(.yardlet(.caption, scale: scale))
            .foregroundStyle(isHovering ? .primary : .secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 4)
            .padding(.leading, 6)
            .padding(.trailing, 8)
            .background(isHovering ? ParityTheme.hoverFill : .clear,
                        in: RoundedRectangle(cornerRadius: ParityRadius.control, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .parityPointer()
        .pointerHover { isHovering = $0 }
        .help(L10n.string("View replies"))
        .accessibilityLabel(L10n.string("Reply to"))
        .accessibilityValue(accessibilityText)
        .frame(maxWidth: ConversationLayout.sentBubbleMaximumWidth, alignment: alignsTrailing ? .trailing : .leading)
    }

    private var accessibilityText: String {
        switch quote {
        case let .text(text): text
        case .attachment: L10n.string("Attachment")
        case .deleted: L10n.string("Message deleted")
        }
    }
}

struct PersonalAgentReplyIndicator: View {
    let count: Int?
    let open: () -> Void
    @Environment(\.yardletInterfaceScale) private var scale

    static func title(_ count: Int?) -> String {
        switch count {
        case nil: L10n.string("View replies")
        case 1?: L10n.string("1 reply")
        case let value?: L10n.format("%lld replies", Int64(value))
        }
    }

    @State private var isHovering = false

    var body: some View {
        Button(action: open) {
            HStack(spacing: 5) {
                Image(systemName: "bubble.left.and.bubble.right")
                    .font(.system(size: 10.5 * scale, weight: .medium))
                    .foregroundStyle(ParityTheme.accent)
                Text(Self.title(count))
                    .foregroundStyle(isHovering ? .primary : .secondary)
            }
            .font(.yardlet(.caption, scale: scale).weight(.medium))
            .padding(.horizontal, 9)
            .frame(height: 24 * scale)
            .background(isHovering ? ParityTheme.hoverFill : ParityTheme.subtleFill, in: Capsule())
            .overlay { Capsule().strokeBorder(ParityTheme.separator, lineWidth: 1) }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .parityPointer()
        .pointerHover { isHovering = $0 }
        .accessibilityLabel(Self.title(count))
    }
}

struct PersonalAgentReplyArea<Composer: View>: View {
    let conversation: PersonalAgentConversation
    let viewportHeight: CGFloat
    let actions: PersonalAgentReplyActions
    let rows: PersonalAgentReplyRows
    @ViewBuilder let composer: (_ focusRequest: String?, _ keys: PersonalAgentReplyKeys,
                                _ onEscape: @escaping () -> Void) -> Composer
    @State private var composerHeight: CGFloat = 0
    @State private var panelHeight: CGFloat = 0
    @State private var keys = PersonalAgentReplyKeys()
    @Environment(\.yardletInterfaceScale) private var scale
    @Environment(\.colorScheme) private var colorScheme

    static var inset: CGFloat { 12 }

    var body: some View {
        let focus = conversation.replies.focus
        let thread = focus.flatMap { conversation.replies.threads[$0.rootID] }
        composer(focus?.rootID, keys, escape)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { composerHeight = $0 }
            .background(alignment: .bottom) {
                if thread != nil {
                    let shape = RoundedRectangle(cornerRadius: ParityRadius.composer + Self.inset / 2, style: .continuous)
                    let dark = colorScheme == .dark
                    shape
                        .fill(ParityTheme.elevated)
                        .overlay { shape.strokeBorder(dark ? ParityTheme.strongSeparator : ParityTheme.separator, lineWidth: 1) }
                        .shadow(color: .black.opacity(dark ? 0.30 : 0.06), radius: 2, y: 1)
                        .shadow(color: .black.opacity(dark ? 0.45 : 0.12), radius: 18, y: 8)
                        .background(PersonalAgentReplyPanelMonitor(keys: keys, onOutside: actions.close))
                        .frame(height: panelHeight + composerHeight + Self.inset)
                        .padding(.horizontal, -Self.inset)
                        .offset(y: Self.inset)
                        .accessibilityHidden(true)
                }
            }
            .overlay(alignment: .bottom) {
                if let thread {
                    PersonalAgentReplyPanel(thread: thread, maximumHeight: max(140, viewportHeight - 72),
                                            close: actions.close, loadOlder: actions.loadOlder, refresh: actions.refresh,
                                            rows: rows)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { panelHeight = $0 }
                        .padding(.horizontal, -Self.inset)
                        .onMacShortcutExit(perform: escape)
                        .id(thread.rootID)
                        .offset(y: -composerHeight)
                }
            }
    }

    private func escape() {
        guard conversation.replies.focus != nil, !keys.isComposing(NSApp.currentEvent) else { return }
        actions.close()
    }
}

struct PersonalAgentReplyRows {
    let look: PersonalAgentReplyRowLook
    let inputs: (_ message: PersonalAgentMessage, _ startsRun: Bool) -> PersonalAgentReplyRowInputs
    let content: (_ message: PersonalAgentMessage, _ startsRun: Bool) -> AnyView
}

struct PersonalAgentReplyRowLook: Equatable {
    let agent: PersonalAgentIdentity
    let name: String
    let avatar: String
    let sheet: ObjectIdentifier?
    let isLoadingAttachment: Bool
}

struct PersonalAgentReplyRowInputs: Equatable {
    let message: PersonalAgentMessage
    let startsRun: Bool
    let request: ObjectIdentifier?
    let optionChosen: Int?
    let optionAnswered: Bool
}

private struct PersonalAgentReplyPanel: View {
    let thread: PersonalAgentReplyThread
    let maximumHeight: CGFloat
    let close: () -> Void
    let loadOlder: () -> Void
    let refresh: () -> Void
    let rows: PersonalAgentReplyRows
    @State private var table = PersonalAgentReplyTableState()
    @State private var autoRead: (cursor: PersonalAgentReplyThread.Cursor, count: Int)?
    @Environment(\.yardletInterfaceScale) private var scale
    @Environment(\.colorScheme) private var colorScheme

    private var showsEarlier: Bool { thread.cursor != .end || thread.olderFailure != nil }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "bubble.left.and.bubble.right")
                    .font(.system(size: 11 * scale, weight: .medium))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(L10n.string("Replies")).font(.parity(.control, weight: .semibold, scale: scale))
                Spacer()
                ParityHeaderButton(systemName: "xmark", help: L10n.string("Close replies"), action: close)
                    .accessibilityLabel(L10n.string("Close replies"))
            }
            .padding(.leading, 14)
            .padding(.trailing, 8)
            .frame(height: 40)
            .environment(\.parityHeaderControls, true)
            .overlay(alignment: .bottom) { Rectangle().fill(ParityTheme.separator).frame(height: 1).padding(.horizontal, 14) }
            if let failure = thread.latestFailure {
                PersonalAgentNotice(text: L10n.string("Replies could not be refreshed.")) {
                    Button(L10n.string("Try again"), action: refresh)
                }
                .help(failure.message)
                .padding(.horizontal, 14)
                .padding(.top, 8)
            }
            PersonalAgentReplyTable(
                messages: thread.messages,
                earlier: showsEarlier ? .init(signature: earlierSignature, content: AnyView(earlier)) : nil,
                showsEmpty: thread.messages.isEmpty && !showsEarlier,
                empty: AnyView(Text(L10n.string("No replies loaded")).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).padding(.vertical, 12)),
                rows: rows, state: table, readEarlierByItself: readEarlierByItself)
                .frame(height: min(max(table.contentHeight, 44), maximumHeight))
                .overlay(alignment: .bottom) {
                    if !table.isFollowing, let last = thread.messages.last?.id, last != table.seenLast, table.seenLast != nil {
                        Button { table.showEnd() } label: {
                            Label(L10n.string("New replies"), systemImage: "arrow.down")
                                .font(.yardlet(.caption, scale: scale).weight(.medium))
                                .padding(.horizontal, 10)
                                .frame(height: 26 * scale)
                                .background(ParityTheme.elevated, in: Capsule())
                                .overlay {
                                    Capsule().strokeBorder(colorScheme == .dark ? ParityTheme.strongSeparator : ParityTheme.separator,
                                                           lineWidth: 1)
                                }
                                .shadow(color: .black.opacity(colorScheme == .dark ? 0.40 : 0.12), radius: 8, y: 2)
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .parityPointer()
                        .help(L10n.string("Scroll to new replies"))
                        .padding(.bottom, 6)
                    }
                }
            Color.clear.frame(height: 8)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var earlierSignature: String {
        "\(thread.isLoadingOlder)|\(thread.olderFailure.map { "\($0)" } ?? "")|\(scale)"
    }

    private var earlier: some View {
        HStack(spacing: 8) {
            if thread.isLoadingOlder {
                ProgressView().controlSize(.small)
                Text(L10n.string("Loading earlier replies…"))
            } else if thread.olderFailure != nil {
                Text(L10n.string("Earlier replies could not be loaded.")).help(thread.olderFailure?.message ?? "")
                PersonalAgentTextButton(title: L10n.string("Try again"), action: readEarlier)
            } else {
                PersonalAgentTextButton(title: L10n.string("Load earlier replies"), action: readEarlier)
            }
        }
        .font(.yardlet(.caption, scale: scale))
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity)
        .frame(height: 28)
    }

    private func readEarlierByItself() {
        guard thread.hasRead, !thread.isLoadingOlder, thread.olderFailure == nil, case .before = thread.cursor else { return }
        if let autoRead, autoRead.cursor == thread.cursor || thread.messages.count <= autoRead.count { return }
        autoRead = (thread.cursor, thread.messages.count)
        loadOlder()
    }

    private func readEarlier() {
        guard !thread.isLoadingOlder, thread.cursor != .end else { return }
        loadOlder()
    }
}

private struct PersonalAgentReplyRowEnvironment: ViewModifier {
    let environment: EnvironmentValues
    let controls: ConversationTurnControls

    func body(content: Content) -> some View {
        content
            .environment(\.colorScheme, environment.colorScheme)
            .environment(\.locale, environment.locale)
            .environment(\.layoutDirection, environment.layoutDirection)
            .environment(\.yardletInterfaceScale, environment.yardletInterfaceScale)
            .modifier(MacThemeContent(theme: environment.yardletColorTheme))
            .environment(\.yardletCodeFont, environment.yardletCodeFont)
            .environment(\.conversationFind, environment.conversationFind)
            .environment(\.conversationFindSlot, environment.conversationFindSlot)
            .environment(\.conversationMessageActions, environment.conversationMessageActions)
            .environment(\.openImageViewer, environment.openImageViewer)
            .environment(\.pauseTranscriptFollowing, environment.pauseTranscriptFollowing)
            .environment(\.personalAgentConfirmationPrompt, environment.personalAgentConfirmationPrompt)
            .environment(\.personalAgentOriginalOpener, environment.personalAgentOriginalOpener)
            .environment(\.revealsSentMessageActions, controls.revealsActions)
            .environment(\.transcriptCopyDetails, environment.transcriptCopyDetails)
            .environment(\.transcriptWorkspaceURL, environment.transcriptWorkspaceURL)
    }
}

@MainActor
final class PersonalAgentReplyRowHosting {
    enum Shown: Equatable {
        case message(PersonalAgentReplyRowInputs, PersonalAgentReplyRowLook)
        case other(String)
    }

    let controller = NSHostingController(rootView: AnyView(EmptyView()))
    private let controls = ConversationTurnControls()
    private var shown: (shown: Shown, environment: ConversationTurnLook)?
    private var heights: [CGFloat: CGFloat] = [:]
    private var reportedHeight: CGFloat?
    var onResize: () -> Void = {}
#if DEBUG
    nonisolated(unsafe) static var alive = 0
#endif

    init() {
        controller.sizingOptions = []
#if DEBUG
        ViewBodyCensus.note(.personalAgentReplyRowHosting)
        Self.alive += 1
#endif
    }

    deinit {
#if DEBUG
        Self.alive -= 1
#endif
    }

    @discardableResult
    func show(_ shown: Shown, identity: String, environment: EnvironmentValues, content: () -> AnyView) -> Bool {
        controls.update(environment)
        let look = ConversationTurnLook(environment)
        if let current = self.shown, current.shown == shown, current.environment == look { return false }
        self.shown = (shown, look)
#if DEBUG
        ViewBodyCensus.note(.personalAgentReplyRowGraph)
#endif
        heights = [:]
        reportedHeight = nil
        controller.rootView = AnyView(
            content()
                .id(identity)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [weak self] height in
                    self?.contentHeightChanged(height)
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .modifier(PersonalAgentReplyRowEnvironment(environment: environment, controls: controls))
        )
        return true
    }

    private func contentHeightChanged(_ height: CGFloat) {
        guard height != reportedHeight else { return }
        let first = reportedHeight == nil
        reportedHeight = height
        heights = [:]
        if !first { onResize() }
    }

    func size(forWidth width: CGFloat) -> CGSize {
        if let height = heights[width] { return CGSize(width: width, height: height) }
        let size = controller.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
        let height = ceil(size.height)
        heights[width] = height
        return CGSize(width: width, height: height)
    }
}

@MainActor
final class PersonalAgentReplyKeys {
    fileprivate var composingEscape: TimeInterval?
    fileprivate weak var window: NSWindow?
    fileprivate weak var previousFocus: NSResponder?
    fileprivate var closedByPress = false

    func isComposing(_ event: NSEvent?) -> Bool {
        if (window?.firstResponder as? NSTextView)?.hasMarkedText() == true { return true }
        guard let event, event.type == .keyDown, event.keyCode == 53, let composing = composingEscape else { return false }
        return composing == event.timestamp
    }
}

struct PersonalAgentReplyPanelMonitor: NSViewRepresentable {
    let keys: PersonalAgentReplyKeys
    let onOutside: () -> Void

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        view.keys = keys
        view.onOutside = onOutside
        return view
    }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.keys = keys
        view.onOutside = onOutside
        view.isEnabled = context.environment.isEnabled
    }

    final class MonitorView: NSView {
        var keys: PersonalAgentReplyKeys?
        var onOutside: () -> Void = {}
        var isEnabled = true
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeMonitor()
            guard let window else { return }
            keys?.window = window
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]) { [weak self] event in
                self?.observe(event)
                return event
            }
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil { removeMonitor() }
            super.viewWillMove(toWindow: newWindow)
        }

        private func removeMonitor() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        func observe(_ event: NSEvent) {
            guard isEnabled, let window, event.window === window else { return }
            if event.type == .keyDown {
                guard event.keyCode == 53 else { return }
                let composing = (window.firstResponder as? NSTextView)?.hasMarkedText() == true
                keys?.composingEscape = composing ? event.timestamp : nil
                return
            }
            guard !bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
            keys?.closedByPress = true
            let close = onOutside
            DispatchQueue.main.async { close() }
        }

    }
}

struct PersonalAgentComposerFocus: NSViewRepresentable {
    let request: String?
    let keys: PersonalAgentReplyKeys?

    func makeNSView(context: Context) -> FocusView { FocusView() }

    func updateNSView(_ view: FocusView, context: Context) { view.update(request, keys: keys) }

    final class FocusView: NSView {
        private var request: String?
        nonisolated(unsafe) private var observation: NSObjectProtocol?

        deinit { if let observation { NotificationCenter.default.removeObserver(observation) } }

        private func disarm() {
            if let observation { NotificationCenter.default.removeObserver(observation) }
            observation = nil
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func update(_ next: String?, keys: PersonalAgentReplyKeys?) {
            guard next != request else { return }
            let opening = request == nil
            request = next
            disarm()
            guard let window else { return }
            guard next != nil else { return restoreFocus(in: window, keys: keys) }
            if opening {
                keys?.previousFocus = Self.owner(of: window.firstResponder)
                keys?.closedByPress = false
            }
            guard !owns(window.firstResponder) else { return }
            observation = NotificationCenter.default.addObserver(forName: NSTextView.didChangeSelectionNotification,
                                                                 object: nil, queue: .main) { [weak self] note in
                let editor = note.object as? NSTextView
                MainActor.assumeIsolated { self?.selectionChanged(in: editor) }
            }
        }

        private func selectionChanged(in editor: NSTextView?) {
            guard let editor, let window, window.firstResponder === editor, owns(editor) else { return }
            let length = (editor.string as NSString).length
            guard length > 0, editor.selectedRange() == NSRange(location: 0, length: length) else { return disarm() }
            editor.setSelectedRange(NSRange(location: length, length: 0))
        }

        private func restoreFocus(in window: NSWindow, keys: PersonalAgentReplyKeys?) {
            guard let keys, !keys.closedByPress, let previous = keys.previousFocus as? NSView, previous.window === window,
                  Self.owner(of: window.firstResponder) !== previous else { return }
            window.makeFirstResponder(previous)
        }

        private static func owner(of responder: NSResponder?) -> NSResponder? {
            if let editor = responder as? NSTextView, editor.isFieldEditor, let field = editor.delegate as? NSResponder { return field }
            return responder
        }

        private func owns(_ responder: NSResponder?) -> Bool {
            guard let editor = responder as? NSTextView, editor.isFieldEditor, let field = editor.delegate as? NSView,
                  let window, field.window === window else { return false }
            let frame = field.convert(field.bounds, to: nil)
            return convert(bounds, to: nil).contains(CGPoint(x: frame.midX, y: frame.midY))
        }
    }
}
