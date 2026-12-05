import Foundation
import Observation
import YardletRemote

/// A host's task browser as this Mac's window shows it (docs/REMOTE_PROTOCOL.md §15.25): the task's tabs, the watched
/// tab's latest picture, and the person's input to it. One task's browser at a time, while the window's browser panel
/// is open; frames stay in memory only and go with the panel. While the panel shows none of its tabs, the list of the
/// task the window shows is followed alone, where the host offers that (`listsTabs`), so the panel lists the task's tabs
/// as the host's own panel does.
@MainActor
@Observable
final class RemoteBrowserModel {
    @MainActor @Observable
    fileprivate final class TabList {
        var tabs: [RemoteBrowserTab]
        init(_ tabs: [RemoteBrowserTab]) { self.tabs = tabs }
    }
    private var rememberedTabs: [String: TabList] = [:]

    func tabs(for taskID: String) -> [RemoteBrowserTab] {
        self.taskID == taskID ? tabs : rememberedTabs[taskID]?.tabs ?? []
    }

    func forgetTask(_ taskID: String) {
        rememberedTabs[taskID] = nil
        if followedTaskID == taskID { follow(nil) }
        if self.taskID == taskID { hide() }
    }

    private func remember(_ tabs: [RemoteBrowserTab], for taskID: String) {
        if let list = rememberedTabs[taskID] { list.tabs = tabs }
        else { rememberedTabs[taskID] = TabList(tabs) }
    }

    struct Frame: Equatable {
        var number: Int
        var image: Data
        var width: Int
        var height: Int
        /// The visible page's size in CSS pixels: what input counts in.
        var viewportWidth: Double
        var viewportHeight: Double
    }

    /// The task whose browser the panel shows; nil while the panel is closed.
    private(set) var taskID: String?
    private(set) var tabs: [RemoteBrowserTab] = [] {
        didSet { holdMayHaveEnded() }
    }
    private(set) var tabID: String? {
        didSet { holdMayHaveEnded() }
    }
    /// Counts the presses and keys the agent's hold kept from the page, for the hold's pill to answer them.
    private(set) var heldPresses = 0
    /// The tab this window took control of, whose hold shows no more until the host's list says it ended.
    private var takenTabID: String?
    private(set) var frame: Frame?
    /// The host answered the watch: the list is the host's.
    private(set) var isListed = false
    /// The last input the host refused, in a line for the panel.
    var refusal: String?
    var canControlTabs = false
    /// The host takes the answer to a site's permission prompt from here (`tabPermissions`).
    var answersPermissions = false
    /// The host takes ⌘C and ⌘X and sends what the page copies after this window's input (`tabCopy`).
    var copiesFromPage = false
    /// Puts what the host's page copied on this computer's clipboard; the app sets it.
    @ObservationIgnored var copyText: (String) -> Void = { _ in }
    /// The prompt answered from here: its bar stays down while the host's list still has it.
    private(set) var answeredPrompt: Int?
    /// The host follows a task's list without a watched tab (`listOnly`).
    @ObservationIgnored var listsTabs = false
    /// The host sends the next frame while the last one's acknowledgement is on its way (`tabFramesInFlight`): frames
    /// show in the order they come, so the window asks for two.
    @ObservationIgnored var takesFramesInFlight = false
    /// The task the window shows, whose list is followed while the panel shows none of its tabs.
    @ObservationIgnored private(set) var followedTaskID: String?

    /// The host's name, for the panel's words.
    @ObservationIgnored var hostName = ""
    /// The largest picture to ask for: the panel's page area in pixels.
    @ObservationIgnored private(set) var pictureSize = (width: RemoteProtocol.defaultTabFrameWidth, height: RemoteProtocol.defaultTabFrameHeight)
    /// The size the tab lays out at while the panel watches it: the panel's page area in points, which the page takes as
    /// CSS pixels, as in the host's own panel, at any width a desktop page and never a phone's. Nil before the panel's
    /// first layout.
    @ObservationIgnored private(set) var viewport: RemoteTabViewport?
    /// Sends a request in the order of the ones before it.
    @ObservationIgnored var send: (RemoteRequest, ((RemoteResponse) -> Void)?) -> Void = { _, _ in }
    @ObservationIgnored private var scroll: (x: Double, y: Double, deltaX: Double, deltaY: Double)?
    @ObservationIgnored private var scrollFlush: Task<Void, Never>?
    @ObservationIgnored private var selectionRevision = 0
    @ObservationIgnored private var watchRevision = 0
    /// The watch that takes the panel's new size, once the panel rests.
    @ObservationIgnored private var panelResize: Task<Void, Never>?
    /// How long the panel stays at a size before the tab takes it: a dragged divider moves it on every frame.
    nonisolated static let panelRest: Duration = .milliseconds(200)

    var watchedTab: RemoteBrowserTab? { tabs.first { $0.tabId == tabID } }

    /// The agent holds the watched tab on the host (`agentHolding`): its page takes none of this window's input until
    /// the person takes control, as on the host's own panel.
    var isAgentHolding: Bool { watchedTab?.agentHolding == true && takenTabID != tabID }

    private func holdMayHaveEnded() {
        guard watchedTab?.agentHolding != true else { return }
        takenTabID = nil
        if heldPresses != 0 { heldPresses = 0 }
    }

    /// The hold's Take control: the host gives the page back to the person, and its list says the hold ended.
    func takeControl() {
        guard let taskID, let tabID, isAgentHolding else { return }
        takenTabID = tabID
        // A wheel the hold kept out does not follow the page back.
        dropScroll()
        send(.takeTabControl(taskID: taskID, tabID: tabID)) { [weak self] response in
            guard let self, !response.ok else { return }
            if self.takenTabID == tabID { self.takenTabID = nil }
            guard self.taskID == taskID else { return }
            self.refusal = Self.refusal(response.error, host: self.hostName)
        }
    }

    /// A key the hold kept from the page before it reached the input method.
    func noteHeldKey() {
        if isAgentHolding { heldPresses &+= 1 }
    }

    /// The person's own input to the page, which a tab the agent holds keeps out (§15.25): all but Back, Forward and
    /// Reload, and ⌘C.
    static func isPageInput(_ input: RemoteTabInput) -> Bool {
        input.kind != .navigate && !(input.kind == .key && input.key == "Meta+c")
    }

    /// The watched tab's permission prompt for the panel's bar, while the host takes its answer from here and it was not
    /// answered already.
    var shownPermission: RemoteTabPermission? {
        guard answersPermissions, let permission = watchedTab?.permission, permission.prompt != answeredPrompt else { return nil }
        return permission
    }

    // MARK: - Watching

    /// Opens the panel on the task's browser: the tab named, else the one its host's panel shows.
    func show(taskID: String, tabID: String? = nil) {
        selectionRevision += 1
        if self.taskID != taskID {
            dropScroll()
            tabs = rememberedTabs[taskID]?.tabs ?? []
            self.tabID = nil
            isListed = false
            frame = nil
        }
        self.taskID = taskID
        refusal = nil
        watch(tabID ?? self.tabID)
    }

    func hide() {
        dropScroll()
        selectionRevision += 1
        watchRevision += 1
        guard let taskID else { return }
        self.taskID = nil
        tabs = []
        tabID = nil
        frame = nil
        isListed = false
        panelResize?.cancel()
        followList(ending: taskID)
    }

    /// Watches the task's tab again after a new connection: what the panel showed, or its host's front tab; with the
    /// panel on none, the list of the task the window shows.
    func rewatch() {
        dropScroll()
        // A Take control whose answer the old connection lost: the host's list says again whether the agent holds it.
        takenTabID = nil
        if taskID != nil { watch(tabID) } else { followList(ending: nil) }
    }

    /// The task the window shows now, or nil for none: its list is followed while the panel shows none of its tabs.
    func follow(_ taskID: String?) {
        guard taskID != followedTaskID else { return }
        let previous = followedTaskID
        followedTaskID = taskID
        // The panel's watch of a tab follows its task's list itself.
        if self.taskID == nil, listsTabs { followList(ending: previous) }
    }

    /// Follows the list of the task the window shows, without a watched tab: nothing is painted, opened or pictured on
    /// the host. With no task to follow, or a host that does not offer it, the watch of `ending` stops.
    private func followList(ending: String?) {
        watchRevision += 1
        guard listsTabs, let task = followedTaskID else {
            if let ending { send(.unwatchTab(taskID: ending), nil) }
            return
        }
        let revision = watchRevision
        send(.watchTab(taskID: task, tabID: nil, maxWidth: nil, maxHeight: nil, listOnly: true)) { [weak self] response in
            guard let self, self.taskID == nil, self.watchRevision == revision, response.ok else { return }
            self.remember(response.tabs ?? [], for: task)
        }
    }

    func select(_ tabID: String) {
        selectionRevision += 1
        guard tabID != self.tabID else { return }
        dropScroll()
        watch(tabID)
    }

    /// The panel's page area changed, in points, at `scale` pixels a point: the tab lays out at that size and the picture
    /// is asked for at its pixels, once the panel rests there.
    func setPanelSize(width: Double, height: Double, scale: Double) {
        guard width.isFinite, height.isFinite, scale.isFinite, width >= 1, height >= 1, scale > 0 else { return }
        func within(_ value: Double, _ range: ClosedRange<Int>) -> Int { min(max(Int(value.rounded()), range.lowerBound), range.upperBound) }
        let viewport = RemoteTabViewport(width: within(width, RemoteProtocol.tabViewportWidths),
                                         height: within(height, RemoteProtocol.tabViewportHeights), mobile: false)
        let picture = (width: within(width * scale, 320...RemoteProtocol.maxTabFrameSide),
                       height: within(height * scale, 320...RemoteProtocol.maxTabFrameSide))
        guard viewport != self.viewport || picture != pictureSize else { return }
        self.viewport = viewport
        pictureSize = picture
        panelResize?.cancel()
        guard taskID != nil else { return }
        panelResize = Task { [weak self] in
            try? await Task.sleep(for: Self.panelRest)
            guard !Task.isCancelled, let self else { return }
            self.watch(self.tabID)
        }
    }

    private func watch(_ tabID: String?) {
        guard let taskID else { return }
        if tabID != self.tabID { dropScroll() }
        watchRevision += 1
        let revision = watchRevision
        panelResize?.cancel()
        if tabID != self.tabID { frame = nil }
        self.tabID = tabID
        send(.watchTab(taskID: taskID, tabID: tabID, maxWidth: pictureSize.width, maxHeight: pictureSize.height,
                       viewport: viewport, framesInFlight: takesFramesInFlight ? 2 : nil)) { [weak self] response in
            guard let self, self.taskID == taskID, self.watchRevision == revision else { return }
            if response.ok {
                self.tabs = response.tabs ?? []
                self.remember(self.tabs, for: taskID)
                self.isListed = true
                if self.tabID != response.tabId { self.dropScroll(); self.frame = nil }
                self.tabID = response.tabId
            } else if response.error?.code == .notFound, tabID != nil {
                self.watch(nil)
            } else {
                self.isListed = true
            }
        }
    }

    // MARK: - What the host sends

    func receive(_ event: RemoteEvent) {
        // Every frame is acknowledged, also one of a tab or task no longer shown: the host paces a connection's frames
        // by its acknowledgements, whatever it watches (§15.25).
        if event.event == .tabFrame, let number = event.frame {
            send(.tabFrameAck(taskID: event.taskId ?? "", tabID: event.tabId ?? "", frame: number), nil)
        }
        if event.event == .browserTabsChanged, let taskID = event.taskId { remember(event.tabs ?? [], for: taskID) }
        // The host sends a page's copy only to the connection whose own input led to it: it is this window's copy, as
        // one made on this computer, wherever the panel is now.
        if event.event == .tabCopied, let text = event.text, !text.isEmpty {
            copyText(text)
            return
        }
        guard let taskID, event.taskId == taskID else { return }
        switch event.event {
        case .tabFrame:
            guard event.tabId == tabID, let number = event.frame, let image = event.image else { return }
            frame = Frame(number: number, image: image, width: event.width ?? 0, height: event.height ?? 0,
                          viewportWidth: event.viewportWidth ?? 0, viewportHeight: event.viewportHeight ?? 0)
        case .browserTabsChanged:
            tabs = event.tabs ?? []
            // The watched tab closed, or the task had none: the host's front tab now.
            if let tabID, !tabs.contains(where: { $0.tabId == tabID }) {
                watch(tabs.first { $0.active == true }?.tabId ?? tabs.first?.tabId)
            } else if tabID == nil, !tabs.isEmpty {
                watch(nil)
            }
        default:
            break
        }
    }

    /// Opens on the host, so loopback addresses refer to the host's development servers.
    func openAddress(_ address: String, inNewTab: Bool = false) {
        guard canControlTabs, let taskID else { return }
        selectionRevision += 1
        let revision = selectionRevision
        send(.openTab(taskID: taskID, tabID: inNewTab ? nil : tabID, address: address)) { [weak self] response in
            guard let self, self.taskID == taskID, self.selectionRevision == revision else { return }
            if response.ok { self.watch(response.tabId) }
            else if response.error?.code == .notAllowed,
                    (try? BrowserURLPolicy.addressFieldURL(address)).flatMap(BrowserURLPolicy.scheme(of:)) == "file" {
                // A file outside the task's opens only from the host's own screen, or where the task's agent opened it.
                self.refusal = L10n.format("Files outside this task's folders open only on %@.", self.hostName)
            } else { self.refusal = Self.refusal(response.error, host: self.hostName) }
        }
    }

    /// Answers the watched tab's permission prompt on the host, as its panel's permission bar does. The bar goes at once;
    /// it comes back with the host's refusal unless the prompt is no longer up there.
    func answerPermission(_ answer: RemoteTabPermissionAnswer) {
        guard let taskID, let tabID, let permission = shownPermission else { return }
        answeredPrompt = permission.prompt
        send(.answerTabPermission(taskID: taskID, tabID: tabID, prompt: permission.prompt, answer: answer)) { [weak self] response in
            guard let self, !response.ok else { return }
            let gone = response.error?.code == .notFound
            if !gone, self.answeredPrompt == permission.prompt { self.answeredPrompt = nil }
            guard self.taskID == taskID else { return }
            // Answered on the host meanwhile, or the page moved on or closed: nothing waits for this answer.
            self.refusal = gone ? L10n.string("This permission request is no longer open.")
                : Self.refusal(response.error, host: self.hostName)
        }
    }

    func closeTab(_ tabID: String) {
        guard canControlTabs, let taskID else { return }
        send(.closeTab(taskID: taskID, tabID: tabID)) { [weak self] response in
            guard let self, self.taskID == taskID else { return }
            if !response.ok { self.refusal = Self.refusal(response.error, host: self.hostName) }
        }
    }

    /// Closing background side-panel tabs borrows one watch for the batch, without showing their pages.
    func closeTabs(_ tabIDs: [String], in taskID: String) {
        guard canControlTabs, !tabIDs.isEmpty else { return }
        if self.taskID == taskID { for tabID in tabIDs { closeTab(tabID) }; return }
        let revision = selectionRevision
        let restoreWatch: @MainActor (RemoteBrowserModel) -> Void = { browser in
            if browser.taskID == nil { browser.followList(ending: taskID) }
            else { browser.rewatch() }
        }
        // The list alone where the host offers it: no page is painted for a close.
        send(listsTabs ? .watchTab(taskID: taskID, tabID: nil, maxWidth: nil, maxHeight: nil, listOnly: true)
             : .watchTab(taskID: taskID, tabID: nil, maxWidth: 320, maxHeight: 320)) { [weak self] response in
            guard let self else { return }
            guard self.selectionRevision == revision else { restoreWatch(self); return }
            guard response.ok else {
                self.refusal = Self.refusal(response.error, host: self.hostName)
                restoreWatch(self)
                return
            }
            self.remember(response.tabs ?? [], for: taskID)
            var remaining = tabIDs.count
            for tabID in tabIDs {
                self.send(.closeTab(taskID: taskID, tabID: tabID)) { [weak self] response in
                    guard let self else { return }
                    if !response.ok { self.refusal = Self.refusal(response.error, host: self.hostName) }
                    remaining -= 1
                    if remaining == 0 { restoreWatch(self) }
                }
            }
        }
    }

    // MARK: - Input

    /// A point of the picture as drawn `drawnWidth` wide, in the page's CSS pixels.
    func pagePoint(x: Double, y: Double, drawnWidth: Double) -> (x: Double, y: Double)? {
        guard let frame, drawnWidth > 0, frame.viewportWidth > 0 else { return nil }
        let factor = frame.viewportWidth / drawnWidth
        return (x * factor, y * factor)
    }

    /// ⌘C or ⌘X on the page: the host copies the page's selection, and the text comes back for this computer's
    /// clipboard (`tabCopied`).
    func copy(cut: Bool = false) {
        guard copiesFromPage else { return }
        input(.key(cut ? "Meta+x" : "Meta+c"))
    }

    func input(_ input: RemoteTabInput) {
        guard let taskID, let tabID else { return }
        if isAgentHolding, Self.isPageInput(input) {
            dropScroll()
            if [.click, .key, .text].contains(input.kind) || input.action == "down" { heldPresses &+= 1 }
            return
        }
        if input.kind != .scroll {
            flushScroll()
            scrollFlush?.cancel()
            scrollFlush = nil
        }
        send(.tabInput(taskID: taskID, tabID: tabID, input: input)) { [weak self] response in
            guard let self, !response.ok else { return }
            // The agent took the tab as the input went: its hold says so.
            if response.error?.code == .notAllowed, self.isAgentHolding { return }
            self.refusal = Self.refusal(response.error, host: self.hostName)
        }
    }

    /// Scroll cooldown matching the host's frame interval: short enough to feel responsive over a ~67 ms link, long
    /// enough that a 25 fps host keeps up without queueing.
    nonisolated static let scrollCooldown: Duration = .milliseconds(40)

    /// A wheel's movement, sent on the leading edge and then at most once every cooldown, the deltas between added up.
    /// The cooldown loop runs until a full period passes with nothing to send, so the leading edge fires only after an
    /// idle gap, never right after a cooldown flush.
    func scroll(x: Double, y: Double, deltaX: Double, deltaY: Double) {
        guard !isAgentHolding, taskID != nil, tabID != nil else { return }
        let pending = scroll
        scroll = (x, y, (pending?.deltaX ?? 0) + deltaX, (pending?.deltaY ?? 0) + deltaY)
        guard scrollFlush == nil else { return }
        guard flushScroll() else { return }
        scrollFlush = Task { [weak self] in
            while true {
                try? await Task.sleep(for: Self.scrollCooldown)
                guard !Task.isCancelled, let self else { return }
                guard self.flushScroll() else {
                    self.scrollFlush = nil
                    return
                }
            }
        }
    }

    private func dropScroll() {
        scroll = nil
        scrollFlush?.cancel()
        scrollFlush = nil
    }

    @discardableResult
    private func flushScroll() -> Bool {
        guard let pending = scroll else { return false }
        let deltaX = pending.deltaX.rounded(), deltaY = pending.deltaY.rounded()
        scroll = (pending.x, pending.y, pending.deltaX - deltaX, pending.deltaY - deltaY)
        guard deltaX != 0 || deltaY != 0 else { return false }
        input(RemoteTabInput(kind: .scroll, x: pending.x, y: pending.y, deltaX: deltaX, deltaY: deltaY))
        return true
    }

    static func refusal(_ error: RemoteError?, host: String) -> String {
        switch error?.code {
        case .notAllowed?: L10n.format("A window or dialog over this page waits on %@.", host)
        case .notFound?: L10n.string("This tab is closed.")
        case .rateLimited?: L10n.string("Too many requests. Try again in a moment.")
        default: L10n.string("The page didn't take that.")
        }
    }
}
