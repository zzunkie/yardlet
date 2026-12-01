import AppKit
import SwiftUI

/// A turn drawn in a hosting view of its own (`ConversationTurnHosting`). The window's view graph
/// then holds one platform view for the turn instead of every view inside it: a streamed fragment
/// updates the running turn's own graph and display list, and laying out and drawing the window
/// costs the same whether the conversation is short or long. A turn's hosting is kept with its task
/// (`ConversationRenderState`), so a task opened again shows its turns without building them anew.
struct ConversationTurnHost: NSViewRepresentable, Equatable {
    let turn: ConversationTurn
    /// The part of its turn this row draws (`ConversationTurnRows`).
    var part: ConversationRowPart = .whole
    let context: ConversationItemContext
    let handlers: ConversationTurnHandlers
    /// Where the task keeps its turns' hostings; nil draws the turn in one of its own.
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

    /// The turn's own hosting view, kept with the task or made for it, in a view that takes the presses
    /// the turn's content hands on (`ConversationPressSurface`). A kept one is in no other turn view:
    /// another conversation view showing the same turn makes its own, also while a task's views the
    /// window keeps out of it (`TaskSurfaceHost`) hold the kept one.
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
        // A new turn's view takes the size it was measured at until it is placed: laid out at no size
        // first, its messages were laid out whole at a width they never show at, then again at theirs.
        if nsView.frame.isEmpty, size.width > 0, size.width.isFinite { nsView.frame.size = size }
        return size
    }

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        guard let hosting = coordinator.hosting else { return }
        hosting.relinquish(holder: view)
        coordinator.hosting = nil
        DeferredHostingRelease.enqueue(hosting)
        // The turn view is gone: its hosting is free for the next view of the turn.
        let content = hosting.controller.view
        if content.superview === view {
            content.removeFromSuperview()
        }
    }
}

/// One turn's hosting controller, what it last drew, and its heights by width.
@MainActor
final class ConversationTurnHosting {
    let turnID: String
    let controller = NSHostingController(rootView: AnyView(EmptyView()))
    /// The text of the turn's streaming message since the turn was last drawn whole.
    private let streamedText = ConversationStreamedText()
    fileprivate private(set) var shown: ConversationTurnHost?
    private let controls = ConversationTurnControls()
    private var shownLook: ConversationTurnLook?
    private var heights: [CGFloat: CGFloat] = [:]
    private var reportedHeight: CGFloat?
    /// The turn view grew or shrank on its own, or with a new turn.
    var onResize: () -> Void = {}
    /// The view that draws the turn with this hosting now: a turn view of the stack, or a row list, which
    /// keeps a row's hosting while the row is out of the window. Another view of the conversation makes
    /// its own while it is held.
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
        // A turn sits in the conversation's column, under no bar of the window. Kept to the safe area,
        // its hosting view worked it out anew and asked for layout whenever it moved in the window, as
        // every turn of a scrolling conversation does at every frame, and the window's SwiftUI laid the
        // whole window out again with it.
        controller.safeAreaRegions = []
#if DEBUG
        ViewBodyCensus.note(.conversationTurnHosting)
        PerfMemoryCensus.track(self, .conversationTurnHosting)
        PerfMemoryCensus.track(controller, .conversationTurnController)
#endif
    }

    /// Draws `host` again only when its turn, what the task offers it, or how the conversation looks
    /// changed: the timeline's views are made afresh with each update, and the turns it did not
    /// change keep their graphs untouched. A fragment that changed only the text of the message the
    /// turn streams goes to that message alone (`ConversationTurn.streamedTextChange(from:)`): the
    /// rest of the turn, which drawing it whole compared, laid out and gave the conversation's
    /// environment again, is what it was.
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
                // A turn grows and shrinks on its own too: a fold opens, a card waits, a line streams.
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

/// The text of a message a turn streams, as fragments arrive between the times the turn is drawn
/// whole. The message reads it in place of the text the turn was drawn with; drawing the turn whole
/// again clears it.
@MainActor
@Observable
final class ConversationStreamedText {
    /// A message's words so far, and what "Copy item details" copies of it with them.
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
    /// The streamed text of the turn being drawn (`ConversationStreamedText`).
    var conversationStreamedText: ConversationStreamedText? {
        get { self[ConversationStreamedTextKey.self] }
        set { self[ConversationStreamedTextKey.self] = newValue }
    }
}

extension ConversationTurn {
    /// The message whose text is all that changed from `previous`, and its text now: the turn's last
    /// answer or last item of work, streaming before and after, from a transcript entry or a Codex
    /// agent message, with words before and after (so whether it answers, and so the fold, stays as it
    /// was). Put back to its earlier text, the message and the whole turn must equal `previous`;
    /// anything else that changed with it, in the message or elsewhere in the turn, draws the turn
    /// whole.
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

    /// The text of a message or thought being written: a transcript entry's, or a Codex agent
    /// message or reasoning item's as the conversation shows it.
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

    /// `item` with the text `earlier`, the same message or thought before, had: the text shown,
    /// its record's, and for Codex what its details copy, which are made from the record.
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

/// SwiftUI propagates each value to its readers without replacing the hosted turn or its size cache.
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

/// The environment a turn's views read that changes how they draw. A turn whose content did not
/// change is drawn again only when one of these did; the rest of the environment (actions, closures)
/// is what the turn was last drawn with, as an unchanged `.equatable()` turn kept it before. The
/// system's values are here too, since the turn's hosting view takes the conversation's environment
/// whole: an assistive app starting or a different display.
struct ConversationTurnLook: @MainActor Equatable {
    // The system's.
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
    // The conversation's.
    let scale: CGFloat
    let theme: MacColorTheme
    let codeFont: YardletCodeFont
    let workspaceURL: URL?
    let opensDetailsForReview: Bool
    let find: ObjectIdentifier?
    /// The task a bash row’s actions are bound to.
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

/// What a task's conversation keeps between the times it is shown: its projection and the rows its
/// turns are drawn in (so an unchanged conversation is not projected or split again) and its rows'
/// hostings (so they are not built again). The
/// most recently shown conversations keep their hostings (`recentLimit`); the others let theirs go
/// and build them again when shown.
@MainActor
final class ConversationRenderState {
    static let recentLimit = 4
    private static var recent: [ObjectIdentifier: (state: ConversationRenderState, shown: UInt64)] = [:]
    private static var clock: UInt64 = 0

    let projection = ConversationProjectionCache()
    /// The rows the conversation's turns were last drawn in (`ConversationTurnRows`).
    let parts = ConversationTurnRowCache()
    private var hostings: [String: ConversationTurnHosting] = [:]

    init() {}

    /// The turn's hosting for `holder` (`ConversationTurnHosting.holder`), kept unless another view
    /// holds it now.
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

    /// The row's offers read a usage limit only when it has a card. On a height lookup for the same
    /// turn, reuse the answer instead of looking through its items for the card again.
    fileprivate func drawsLimitCard(for turn: ConversationTurn) -> Bool {
        if let shown = hostings[turn.id]?.shown, turn.isUnchanged(from: shown.turn) {
            return shown.offers.drawsLimitCard
        }
        return turn.drawsLimitCard
    }

    /// Reuse the row order’s array storage while it stays equal so list updates can compare it in constant time.
    private var keptIDs: [String] = []

    /// Lets go of the hostings of turns the conversation no longer draws.
    @discardableResult
    func keep(turnIDs: [String]) -> [String] {
        if keptIDs == turnIDs, !turnIDs.isEmpty { return keptIDs }
        keptIDs = turnIDs
        let kept = Set(turnIDs)
        evict { id, _ in !kept.contains(id) }
        return keptIDs
    }

    fileprivate func dropIfOutsideRecent(_ hosting: ConversationTurnHosting) {
        // Leaving the keep-alive cache could not evict a row while a list or stack held it.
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
