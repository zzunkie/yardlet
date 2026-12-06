import AppKit
import SwiftUI

struct ConversationTurnHost: NSViewRepresentable, Equatable {
    let turn: ConversationTurn
    var part: ConversationRowPart = .whole
    let context: ConversationItemContext
    let handlers: ConversationTurnHandlers
    let renderState: ConversationRenderState?
    fileprivate let offers: ConversationTurnOffers

    init(turn: ConversationTurn, part: ConversationRowPart = .whole, context: ConversationItemContext,
         handlers: ConversationTurnHandlers, renderState: ConversationRenderState?) {
        self.turn = turn
        self.part = part
        self.context = context
        self.handlers = handlers
        self.renderState = renderState
        offers = ConversationTurnOffers(turn: turn, context: context, handlers: handlers,
                                       drawsLimitCard: renderState?.drawsLimitCard(for: turn) ?? turn.drawsLimitCard)
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.part == rhs.part && lhs.renderState === rhs.renderState && lhs.offers == rhs.offers
            && lhs.turn.isUnchanged(from: rhs.turn)
    }

    final class Coordinator {
        var hosting: ConversationTurnHosting?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = ConversationPressSurface()
        let hosting = renderState?.hosting(for: turn.id, holder: view) ?? ConversationTurnHosting(turnID: turn.id)
        context.coordinator.hosting = hosting
        let content = hosting.controller.view
#if DEBUG
        PerfMemoryCensus.track(content, .conversationTurnView)
#endif
        content.frame = view.bounds
        content.autoresizingMask = [.width, .height]
        view.addSubview(content)
        hosting.onResize = { [weak view] in view?.invalidateIntrinsicContentSize() }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        context.coordinator.hosting?.show(self, environment: context.environment)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        guard let size = context.coordinator.hosting?.size(forWidth: proposal.width ?? nsView.bounds.width) else { return nil }
        if nsView.frame.isEmpty, size.width > 0, size.width.isFinite { nsView.frame.size = size }
        return size
    }

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        guard let hosting = coordinator.hosting else { return }
        hosting.relinquish(holder: view)
        coordinator.hosting = nil
        DeferredHostingRelease.enqueue(hosting)
        let content = hosting.controller.view
        if content.superview === view {
            content.removeFromSuperview()
        }
    }
}

@MainActor
final class ConversationTurnHosting {
    let turnID: String
    let controller = NSHostingController(rootView: AnyView(EmptyView()))
    private let streamedText = ConversationStreamedText()
    fileprivate private(set) var shown: ConversationTurnHost?
    private let controls = ConversationTurnControls()
    private var shownLook: ConversationTurnLook?
    private var heights: [CGFloat: CGFloat] = [:]
    private var reportedHeight: CGFloat?
    var onResize: () -> Void = {}
    weak var holder: AnyObject?
    fileprivate weak var cache: ConversationRenderState?

    func relinquish(holder: AnyObject) {
        guard self.holder == nil || self.holder === holder else { return }
        onResize = {}
        self.holder = nil
        cache?.dropIfOutsideRecent(self)
    }

    init(turnID: String) {
        self.turnID = turnID
        controller.sizingOptions = []
        controller.safeAreaRegions = []
#if DEBUG
        ViewBodyCensus.note(.conversationTurnHosting)
        PerfMemoryCensus.track(self, .conversationTurnHosting)
        PerfMemoryCensus.track(controller, .conversationTurnController)
#endif
    }

    func show(_ host: ConversationTurnHost, environment: EnvironmentValues) {
#if DEBUG
        ViewBodyCensus.note(.conversationTurnShow)
#endif
        controls.update(environment)
        let look = ConversationTurnLook(environment)
        if let shown, shown == host, look == shownLook { return }
        if let shown, look == shownLook, shown.offers == host.offers, shown.renderState === host.renderState,
           shown.part == host.part, let change = host.turn.streamedTextChange(from: shown.turn) {
            self.shown = host
            streamedText.set(change.message, for: change.itemID)
            clearHeights()
            return
        }
        shown = host
        shownLook = look
#if DEBUG
        ViewBodyCensus.note(.conversationTurn)
#endif
        clearHeights()
        streamedText.clear()
        controller.rootView = AnyView(
            ConversationTurnView(turn: host.turn, part: host.part, context: host.context, handlers: host.handlers,
                                 offers: host.offers)
                .equatable()
                .environment(\.conversationStreamedText, streamedText)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [weak self] height in
                    self?.contentHeightChanged(height)
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .modifier(ConversationControlEnvironment(controls: controls))
                .environment(\.self, environment)
        )
    }

    private func contentHeightChanged(_ height: CGFloat) {
        guard height != reportedHeight else { return }
        reportedHeight = height
        clearHeights()
        onResize()
    }

    private func clearHeights() {
#if DEBUG
        ViewBodyCensus.note(.conversationHeightInvalidation)
#endif
        heights.removeAll(keepingCapacity: true)
    }

    func size(forWidth width: CGFloat) -> CGSize {
        if let height = heights[width] { return CGSize(width: width, height: height) }
#if DEBUG
        ViewBodyCensus.note(.conversationRowLaidOut)
#endif
        let size = controller.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
        let height = ceil(size.height)
        heights[width] = height
        return CGSize(width: width, height: height)
    }
}

@MainActor
@Observable
final class ConversationStreamedText {
    struct Message: Equatable {
        var text: String
        var copyDetails: String?
    }

    private var messages: [String: Message] = [:]

    func message(for itemID: String) -> Message? { messages[itemID] }

    func set(_ message: Message, for itemID: String) {
        if messages[itemID] != message { messages[itemID] = message }
    }

    func clear() {
        if !messages.isEmpty { messages = [:] }
    }
}

private struct ConversationStreamedTextKey: EnvironmentKey {
    static let defaultValue: ConversationStreamedText? = nil
}

extension EnvironmentValues {
    var conversationStreamedText: ConversationStreamedText? {
        get { self[ConversationStreamedTextKey.self] }
        set { self[ConversationStreamedTextKey.self] = newValue }
    }
}

extension ConversationTurn {
    func streamedTextChange(from previous: ConversationTurn)
        -> (itemID: String, message: ConversationStreamedText.Message)? {
        guard id == previous.id, work.count == previous.work.count, answers.count == previous.answers.count
        else { return nil }
        var restored = self
        let new: ConversationItem
        let old: ConversationItem
        if !answers.sharesStorage(with: previous.answers),
           let last = answers.last, let earlier = previous.answers.last, last != earlier {
            (new, old) = (last, earlier)
            restored.answers[answers.count - 1] = earlier
        } else if !work.sharesStorage(with: previous.work),
                  let last = work.last, let earlier = previous.work.last, last != earlier {
            (new, old) = (last, earlier)
            restored.work[work.count - 1] = earlier
        } else {
            return nil
        }
        guard new.id == old.id, let text = Self.streamingText(of: new), let earlierText = Self.streamingText(of: old),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !earlierText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              Self.item(new, withTextOf: old) == old, restored == previous
        else { return nil }
        return (new.id, ConversationStreamedText.Message(text: text, copyDetails: new.copyDetails))
    }

    private static func streamingText(of item: ConversationItem) -> String? {
        switch item.kind {
        case let .answer(words, true), let .commentary(words, true):
            switch item.source {
            case let .transcript(entry):
                guard case let .assistant(entryText, true) = entry.content, entryText == words else { return nil }
            case let .codex(codexItem, _):
                guard case .agentMessage = codexItem.content else { return nil }
            }
            return words
        case let .reasoning(summary, detail, true):
            switch item.source {
            case let .transcript(entry):
                guard case let .reasoning(entryText, true) = entry.content,
                      summary == nil, detail == entryText else { return nil }
            case let .codex(codexItem, _):
                guard case .reasoning = codexItem.content else { return nil }
            }
            return ConversationLiveWork.thoughtText(of: item) ?? ""
        default:
            return nil
        }
    }

    private static func item(_ item: ConversationItem, withTextOf earlier: ConversationItem) -> ConversationItem {
        guard let text = streamingText(of: earlier) else { return item }
        var item = item
        switch (item.kind, earlier.kind) {
        case (.answer, .answer):
            item.kind = .answer(text: text, isStreaming: true)
        case (.commentary, .commentary):
            item.kind = .commentary(text: text, isStreaming: true)
        case (.reasoning, let .reasoning(summary, detail, true)):
            item.kind = .reasoning(summary: summary, detail: detail, isStreaming: true)
        default:
            break
        }
        switch (item.source, earlier.source) {
        case (.transcript(var entry), .transcript(let earlierEntry)):
            switch (entry.content, earlierEntry.content) {
            case (.assistant(_, true), .assistant(let earlierText, true)):
                entry.content = .assistant(text: earlierText, isStreaming: true)
                item.source = .transcript(entry)
            case (.reasoning(_, true), .reasoning(let earlierText, true)):
                entry.content = .reasoning(text: earlierText, isStreaming: true)
                item.source = .transcript(entry)
            default:
                break
            }
        case (.codex(var codexItem, let turnID), .codex(let earlierItem, _)):
            switch (codexItem.content, earlierItem.content) {
            case (var .agentMessage(message), let .agentMessage(earlierMessage)):
                message.text = earlierMessage.text
                codexItem.content = .agentMessage(message)
                item.source = .codex(codexItem, turnID: turnID)
                item.copyDetails = earlier.copyDetails
            case (.reasoning, let .reasoning(earlierSummary, earlierContent)):
                codexItem.content = .reasoning(summary: earlierSummary, content: earlierContent)
                item.source = .codex(codexItem, turnID: turnID)
                item.copyDetails = earlier.copyDetails
            default:
                break
            }
        default:
            break
        }
        return item
    }
}

@MainActor
@Observable
final class ConversationTurnControls {
    var focus = ControlActiveState.key
    var revealsActions = false
    var shell: ClaudeShellCommandActions?

    func update(_ environment: EnvironmentValues) {
        if focus != environment.controlActiveState { focus = environment.controlActiveState }
        if revealsActions != environment.revealsSentMessageActions { revealsActions = environment.revealsSentMessageActions }
        if shell != environment.claudeShellCommands { shell = environment.claudeShellCommands }
    }
}

private struct ConversationControlEnvironment: ViewModifier {
    let controls: ConversationTurnControls

    func body(content: Content) -> some View {
        content
            .environment(\.controlActiveState, controls.focus)
            .environment(\.revealsSentMessageActions, controls.revealsActions)
            .environment(\.claudeShellCommands, controls.shell)
    }
}

struct ConversationTurnLook: @MainActor Equatable {
    let colorScheme: ColorScheme
    let contrast: ColorSchemeContrast
    let displayScale: CGFloat
    let layoutDirection: LayoutDirection
    let locale: Locale
    let isEnabled: Bool
    let accessibilityEnabled: Bool
    let voiceOverEnabled: Bool
    let reduceMotion: Bool
    let reduceTransparency: Bool
    let differentiateWithoutColor: Bool
    let invertColors: Bool
    let showButtonShapes: Bool
    let scale: CGFloat
    let theme: MacColorTheme
    let codeFont: YardletCodeFont
    let workspaceURL: URL?
    let opensDetailsForReview: Bool
    let find: ObjectIdentifier?
    let shellCommandTask: UUID?
    let modelNames: HarnessModelNames?

    @MainActor
    init(_ environment: EnvironmentValues) {
        colorScheme = environment.colorScheme
        contrast = environment.colorSchemeContrast
        displayScale = environment.displayScale
        layoutDirection = environment.layoutDirection
        locale = environment.locale
        isEnabled = environment.isEnabled
        accessibilityEnabled = environment.accessibilityEnabled
        voiceOverEnabled = environment.accessibilityVoiceOverEnabled
        reduceMotion = environment.accessibilityReduceMotion
        reduceTransparency = environment.accessibilityReduceTransparency
        differentiateWithoutColor = environment.accessibilityDifferentiateWithoutColor
        invertColors = environment.accessibilityInvertColors
        showButtonShapes = environment.accessibilityShowButtonShapes
        scale = environment.yardletInterfaceScale
        theme = environment.yardletColorTheme
        codeFont = environment.yardletCodeFont
        workspaceURL = environment.transcriptWorkspaceURL
        opensDetailsForReview = environment.opensDetailsForReview
        find = environment.conversationFind.map(ObjectIdentifier.init)
        shellCommandTask = environment.claudeShellCommands?.task?.id
        modelNames = environment.harnessModelNames
    }
}

@MainActor
final class ConversationRenderState {
    static let recentLimit = 4
    private static var recent: [ObjectIdentifier: (state: ConversationRenderState, shown: UInt64)] = [:]
    private static var clock: UInt64 = 0

    let projection = ConversationProjectionCache()
    let parts = ConversationTurnRowCache()
    private var hostings: [String: ConversationTurnHosting] = [:]

    init() {}

    func hosting(for turnID: String, holder: AnyObject) -> ConversationTurnHosting {
        Self.touch(self)
        if let hosting = hostings[turnID], hosting.holder == nil || hosting.holder === holder {
            hosting.holder = holder
            return hosting
        }
        let hosting = ConversationTurnHosting(turnID: turnID)
        hosting.holder = holder
        if hostings[turnID] == nil {
            hostings[turnID] = hosting
            hosting.cache = self
        }
        return hosting
    }

    fileprivate func drawsLimitCard(for turn: ConversationTurn) -> Bool {
        if let shown = hostings[turn.id]?.shown, turn.isUnchanged(from: shown.turn) {
            return shown.offers.drawsLimitCard
        }
        return turn.drawsLimitCard
    }

    private var keptIDs: [String] = []

    @discardableResult
    func keep(turnIDs: [String]) -> [String] {
        if keptIDs == turnIDs, !turnIDs.isEmpty { return keptIDs }
        keptIDs = turnIDs
        let kept = Set(turnIDs)
        evict { id, _ in !kept.contains(id) }
        return keptIDs
    }

    fileprivate func dropIfOutsideRecent(_ hosting: ConversationTurnHosting) {
        guard Self.recent[ObjectIdentifier(self)] == nil, hostings[hosting.turnID] === hosting else { return }
        hostings[hosting.turnID] = nil
    }

    private func releaseHostings() {
        evict { _, hosting in hosting.holder == nil }
    }

    private func evict(where shouldRemove: (String, ConversationTurnHosting) -> Bool) {
        for (id, hosting) in hostings where shouldRemove(id, hosting) {
            DeferredHostingRelease.enqueue(hosting)
            hostings[id] = nil
        }
    }

    private static func touch(_ state: ConversationRenderState) {
        clock += 1
        recent[ObjectIdentifier(state)] = (state, clock)
        guard recent.count > recentLimit else { return }
        let stale = recent.values.sorted { $0.shown < $1.shown }.prefix(recent.count - recentLimit)
        for entry in stale {
            DeferredHostingRelease.enqueue(entry.state)
            entry.state.releaseHostings()
            recent[ObjectIdentifier(entry.state)] = nil
        }
    }
}
