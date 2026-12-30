import Foundation
import Observation
import UIKit
import YardletMobileCore
import YardletRemote

@MainActor
@Observable
final class TaskBrowser {
    struct Picture {
        let image: UIImage
        let tabID: String
        let viewportWidth: Double
        let viewportHeight: Double
        let edge: UIColor?
    }

    struct Size: Equatable {
        var viewport: RemoteTabViewport
        var maxWidth: Int
        var maxHeight: Int

        init?(width: Double, height: Double, scale: Double, mode: RemoteTabViewportMode = .auto) {
            guard let fitted = mode.sized(width: width, height: height, scale: scale, autoMobile: nil) else { return nil }
            viewport = fitted.viewport
            maxWidth = fitted.maxWidth
            maxHeight = fitted.maxHeight
        }
    }

    enum Refusal: Equatable {
        case refused(RemoteError?)
        case fileOutside
        case permissionGone
        case codeNotTaken
        case codeGone
    }

    private(set) var isOffered = false
    private(set) var listsTabs = false
    private(set) var controlsTabs = false
    private(set) var answersPermissions = false
    @ObservationIgnored private var copiesFromPage = false
    @ObservationIgnored private var copyPermit = RemoteTabCopyPermit()
    @ObservationIgnored private var takesFramesInFlight = false

    @ObservationIgnored var transport: (RemoteRequest, ((RemoteResponse) -> Void)?) -> Void = { _, _ in }
    @ObservationIgnored var isConnected: () -> Bool = { false }

    private(set) var taskID: String?
    private(set) var tabs: [RemoteBrowserTab] = [] {
        didSet { holdMayHaveEnded() }
    }
    private(set) var tabID: String? {
        didSet { holdMayHaveEnded() }
    }
    private(set) var picture: Picture?
    private(set) var heldPresses = 0
    private var takenTabID: String?
    private(set) var isListed = false
    private(set) var isUnavailable = false
    var refusal: Refusal?
    private(set) var answeredPrompt: Int?
    private(set) var isSendingCode = false
    private(set) var spentCodes: Set<String> = []

    private var remembered: [String: [RemoteBrowserTab]] = [:]
    @ObservationIgnored private var followed: String?
    @ObservationIgnored private var size: Size?
    @ObservationIgnored private var prefersWaiting = false
    @ObservationIgnored private var watchRevision = 0
    @ObservationIgnored private var resize: Task<Void, Never>?
    @ObservationIgnored private var pendingScroll: (x: Double, y: Double, deltaX: Double, deltaY: Double)?
    @ObservationIgnored private var scrollFlush: Task<Void, Never>?
    @ObservationIgnored private var connection = 0
    @ObservationIgnored private var framesArrived = 0
    @ObservationIgnored private var frameShown = 0
    @ObservationIgnored private var geometry: (width: Double, height: Double, scale: Double)?
    @ObservationIgnored private var sizedAt: ContinuousClock.Instant?
    @ObservationIgnored private var noteSettled = false
    @ObservationIgnored private var noteTask: Task<Void, Never>?
    private(set) var viewportNote: RemoteTabViewportNote?
    var viewportMode: RemoteTabViewportMode = .auto {
        didSet { if viewportMode != oldValue { applySize(switched: true) } }
    }

    nonisolated static let resizeRest: Duration = .milliseconds(200)
    nonisolated static let noteSettle: Duration = .seconds(2)
    nonisolated static let noteLinger: Duration = .milliseconds(800)
    nonisolated static let scrollInterval: Duration = .milliseconds(100)

    var watchedTab: RemoteBrowserTab? { tabs.first { $0.tabId == tabID } }

    var isPageShown: Bool { picture.map { $0.tabID == tabID } ?? false }

    var isAgentHolding: Bool { watchedTab?.agentHolding == true && takenTabID != tabID }

    private func holdMayHaveEnded() {
        guard watchedTab?.agentHolding != true else { return }
        takenTabID = nil
        if heldPresses != 0 { heldPresses = 0 }
    }

    func takeControl() {
        guard let taskID, let tabID, isAgentHolding else { return }
        takenTabID = tabID
        dropScroll()
        let sent = send(.takeTabControl(taskID: taskID, tabID: tabID)) { [weak self] response in
            guard let self, !response.ok else { return }
            if self.takenTabID == tabID { self.takenTabID = nil }
            self.refuse(taskID, .refused(response.error))
        }
        if !sent { takenTabID = nil }
    }

    var pendingPermission: RemoteTabPermission? {
        guard answersPermissions, let permission = watchedTab?.permission, permission.prompt != answeredPrompt else { return nil }
        return permission
    }

    func tabs(for taskID: String) -> [RemoteBrowserTab] {
        remembered[taskID] ?? []
    }

    func apply(_ snapshot: RemoteResponse) {
        isOffered = snapshot.browserTabs == true
        listsTabs = isOffered && snapshot.tabLists == true
        controlsTabs = isOffered && snapshot.tabControls == true
        answersPermissions = isOffered && snapshot.tabPermissions == true
        copiesFromPage = isOffered && snapshot.tabCopy == true
        takesFramesInFlight = isOffered && snapshot.tabFramesInFlight == true
    }

    func show(_ taskID: String, tabID: String?) {
        if self.taskID != taskID {
            self.taskID = taskID
            tabs = remembered[taskID] ?? []
            self.tabID = nil
            picture = nil
            isListed = false
            isUnavailable = false
            answeredPrompt = nil
            prefersWaiting = tabID == nil
            dropNote()
        }
        refusal = nil
        watch(tabID ?? self.tabID)
    }

    func hide() {
        guard let taskID else { return }
        self.taskID = nil
        tabs = []
        tabID = nil
        picture = nil
        isListed = false
        isUnavailable = false
        refusal = nil
        answeredPrompt = nil
        resize?.cancel()
        dropNote()
        scrollFlush?.cancel()
        scrollFlush = nil
        pendingScroll = nil
        followList(ending: taskID)
    }

    func follow(_ taskID: String) {
        guard followed != taskID else { return }
        followed = taskID
        if self.taskID == nil { followList(ending: nil) }
    }

    func unfollow(_ taskID: String) {
        guard followed == taskID else { return }
        followed = nil
        if self.taskID == nil { followList(ending: taskID) }
    }

    func rewatch() {
        if taskID != nil {
            watch(tabID)
        } else {
            followList(ending: nil)
        }
    }

    func connectionEnded() {
        connection += 1
        scrollFlush?.cancel()
        scrollFlush = nil
        pendingScroll = nil
        resize?.cancel()
        dropNote()
        answeredPrompt = nil
        takenTabID = nil
        isSendingCode = false
    }

    func select(_ tabID: String) {
        guard tabID != self.tabID else { return }
        prefersWaiting = false
        watch(tabID)
    }

    func setGeometry(width: Double, height: Double, scale: Double) {
        guard width.isFinite, height.isFinite, scale.isFinite, width >= 1, height >= 1, scale > 0 else { return }
        geometry = (width, height, scale)
        applySize(switched: false)
    }

    private func applySize(switched: Bool) {
        guard let geometry,
              let size = Size(width: geometry.width, height: geometry.height, scale: geometry.scale, mode: viewportMode)
        else { return }
        if picture != nil, let shown = self.size, switched || size.viewport != shown.viewport { note(size.viewport) }
        guard size != self.size else { return }
        let clock = ContinuousClock()
        let quiet = switched || sizedAt.map { clock.now - $0 >= Self.resizeRest } ?? true
        sizedAt = clock.now
        self.size = size
        resize?.cancel()
        guard taskID != nil else { return }
        if quiet {
            watch(tabID)
            return
        }
        resize = Task { [weak self] in
            try? await Task.sleep(for: Self.resizeRest)
            guard !Task.isCancelled, let self, self.taskID != nil else { return }
            self.watch(self.tabID)
        }
    }

    private func note(_ viewport: RemoteTabViewport) {
        let note = RemoteTabViewportNote(viewport)
        viewportNote = note
        noteSettled = false
        noteTask?.cancel()
        if let picture, note.isShown(viewportWidth: picture.viewportWidth, viewportHeight: picture.viewportHeight) {
            settleNote()
            return
        }
        noteTask = Task { [weak self] in
            try? await Task.sleep(for: Self.noteSettle)
            guard !Task.isCancelled else { return }
            self?.viewportNote = nil
        }
    }

    private func settleNote() {
        guard viewportNote != nil, !noteSettled else { return }
        noteSettled = true
        noteTask?.cancel()
        noteTask = Task { [weak self] in
            try? await Task.sleep(for: Self.noteLinger)
            guard !Task.isCancelled else { return }
            self?.viewportNote = nil
        }
    }

    private func dropNote() {
        noteTask?.cancel()
        noteTask = nil
        if viewportNote != nil { viewportNote = nil }
    }

    private func followList(ending: String?) {
        watchRevision += 1
        guard let task = followed, listsTabs else {
            if let ending { send(.unwatchTab(taskID: ending)) }
            return
        }
        let revision = watchRevision
        send(.watchTab(taskID: task, tabID: nil, maxWidth: nil, maxHeight: nil, listOnly: true)) { [weak self] response in
            guard let self, response.ok, self.taskID == nil, self.watchRevision == revision else { return }
            self.remember(response.tabs ?? [], for: task)
        }
    }

    private func watch(_ tabID: String?) {
        guard let taskID else { return }
        if tabID != self.tabID {
            self.tabID = tabID
            picture = nil
        }
        guard let size, isOffered else { return }
        resize?.cancel()
        watchRevision += 1
        let revision = watchRevision
        send(.watchTab(taskID: taskID, tabID: tabID, maxWidth: size.maxWidth, maxHeight: size.maxHeight,
                       viewport: size.viewport, framesInFlight: takesFramesInFlight ? 2 : nil)) { [weak self] response in
            guard let self, self.taskID == taskID, self.watchRevision == revision else { return }
            if response.ok {
                self.watched(taskID, response)
            } else if response.error?.code == .notFound, tabID != nil {
                self.watch(nil)
            } else {
                self.isListed = true
                self.isUnavailable = response.error?.code == .unavailable
            }
        }
    }

    private func watched(_ taskID: String, _ response: RemoteResponse) {
        let listed = response.tabs ?? []
        remember(listed, for: taskID)
        tabs = listed
        isListed = true
        isUnavailable = false
        let chosen = response.tabId.flatMap { id in listed.contains { $0.tabId == id } ? id : nil }
        if chosen != tabID {
            tabID = chosen
            picture = nil
        }
        if prefersWaiting {
            prefersWaiting = false
            let waiting = listed.first { $0.requestId != nil } ?? listed.first { $0.waiting != nil }
            if let waiting, waiting.tabId != chosen { watch(waiting.tabId) }
        }
    }

    private func remember(_ tabs: [RemoteBrowserTab], for taskID: String) {
        if remembered[taskID] != tabs { remembered[taskID] = tabs }
    }

    func receive(_ event: RemoteEvent) {
        switch event.event {
        case .tabFrame:
            frame(event)
        case .browserTabsChanged:
            tabsChanged(event)
        case .tabCopied:
            if copiesFromPage, let text = copyPermit.text(of: event) { UIPasteboard.general.string = text }
        default:
            break
        }
    }

    private func frame(_ event: RemoteEvent) {
        guard let number = event.frame else { return }
        let connection = connection
        framesArrived += 1
        let order = framesArrived
        let data = event.image
        Task { [weak self] in
            let decoded = await Self.decode(data)
            guard let self, self.connection == connection else { return }
            self.send(.tabFrameAck(taskID: event.taskId ?? "", tabID: event.tabId ?? "", frame: number))
            guard order > self.frameShown, let taskID = self.taskID, event.taskId == taskID, let tabID = self.tabID,
                  event.tabId == tabID, let viewportWidth = event.viewportWidth, let viewportHeight = event.viewportHeight,
                  viewportWidth > 0, viewportHeight > 0,
                  let decoded else { return }
            self.frameShown = order
            self.picture = Picture(image: decoded.image, tabID: tabID, viewportWidth: viewportWidth,
                                   viewportHeight: viewportHeight, edge: decoded.edge)
            if let note = self.viewportNote, note.isShown(viewportWidth: viewportWidth, viewportHeight: viewportHeight) {
                self.settleNote()
            }
        }
    }

    nonisolated private static func decode(_ data: Data?) async -> (image: UIImage, edge: UIColor?)? {
        guard let data else { return nil }
        return await Task.detached(priority: .userInitiated) {
            guard let image = UIImage(data: data) else { return nil }
            let prepared = image.preparingForDisplay() ?? image
            return (prepared, (prepared.cgImage ?? image.cgImage).flatMap(edgeColor))
        }.value
    }

    nonisolated static func edgeColor(of image: CGImage) -> UIColor? {
        let side = 8
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        var sum = (red: 0, green: 0, blue: 0, count: 0)
        for y in 0..<side {
            for x in 0..<side where (x == 0 || x == side - 1) && y >= side / 2 || y == side - 1 {
                let pixel = (y * side + x) * 4
                sum = (sum.red + Int(data[pixel]), sum.green + Int(data[pixel + 1]), sum.blue + Int(data[pixel + 2]), sum.count + 1)
            }
        }
        let count = CGFloat(sum.count) * 255
        return UIColor(red: CGFloat(sum.red) / count, green: CGFloat(sum.green) / count, blue: CGFloat(sum.blue) / count,
                       alpha: 1)
    }

    private func tabsChanged(_ event: RemoteEvent) {
        guard let taskID = event.taskId else { return }
        let listed = event.tabs ?? []
        remember(listed, for: taskID)
        guard self.taskID == taskID else { return }
        tabs = listed
        if let tabID, !listed.contains(where: { $0.tabId == tabID }) {
            watch(listed.first { $0.active == true }?.tabId ?? listed.first?.tabId)
        } else if tabID == nil, !listed.isEmpty {
            watch(nil)
        }
    }

    func input(_ input: RemoteTabInput) {
        guard let taskID, let tabID else { return }
        if isAgentHolding, input.kind != .navigate, !(input.kind == .key && input.key == "Meta+c") {
            dropScroll()
            if [.click, .key, .text].contains(input.kind) || input.action == "down" { heldPresses &+= 1 }
            return
        }
        if input.kind != .scroll { flushScroll() }
        copyPermit.note(input, taskID: taskID, tabID: tabID)
        let parts = input.kind == .text ? Self.textParts(input.text ?? "").map(RemoteTabInput.text) : [input]
        for part in parts {
            send(.tabInput(taskID: taskID, tabID: tabID, input: part)) { [weak self] response in
                guard let self, !response.ok else { return }
                if response.error?.code == .notAllowed, self.isAgentHolding { return }
                if response.error?.pageWentOn == true { return }
                self.refuse(taskID, .refused(response.error))
            }
        }
    }

    func scroll(x: Double, y: Double, deltaX: Double, deltaY: Double) {
        guard !isAgentHolding else { return }
        let pending = pendingScroll
        pendingScroll = (x, y, (pending?.deltaX ?? 0) + deltaX, (pending?.deltaY ?? 0) + deltaY)
        guard scrollFlush == nil else { return }
        scrollFlush = Task { [weak self] in
            try? await Task.sleep(for: Self.scrollInterval)
            guard !Task.isCancelled, let self else { return }
            self.scrollFlush = nil
            self.flushScroll()
        }
    }

    private func dropScroll() {
        pendingScroll = nil
        scrollFlush?.cancel()
        scrollFlush = nil
    }

    private func flushScroll() {
        guard let pending = pendingScroll else { return }
        scrollFlush?.cancel()
        scrollFlush = nil
        let deltaX = pending.deltaX.rounded(), deltaY = pending.deltaY.rounded()
        pendingScroll = (pending.x, pending.y, pending.deltaX - deltaX, pending.deltaY - deltaY)
        guard deltaX != 0 || deltaY != 0 else { return }
        input(RemoteTabInput(kind: .scroll, x: pending.x, y: pending.y, deltaX: deltaX, deltaY: deltaY))
    }

    func openAddress(_ address: String) {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard controlsTabs, let taskID, !text.isEmpty else { return }
        flushScroll()
        send(.openTab(taskID: taskID, tabID: tabID, address: text)) { [weak self] response in
            guard let self, self.taskID == taskID else { return }
            if response.ok {
                if let opened = response.tabId, !opened.isEmpty {
                    self.prefersWaiting = false
                    self.watch(opened)
                }
            } else if response.error?.code == .notAllowed, text.lowercased().hasPrefix("file:") {
                self.refusal = .fileOutside
            } else {
                self.refusal = .refused(response.error)
            }
        }
    }

    func closeTab(_ tabID: String) {
        guard controlsTabs, let taskID else { return }
        send(.closeTab(taskID: taskID, tabID: tabID)) { [weak self] response in
            guard !response.ok else { return }
            self?.refuse(taskID, .refused(response.error))
        }
    }

    func answerPermission(_ answer: RemoteTabPermissionAnswer) {
        guard let taskID, let tabID, let prompt = pendingPermission?.prompt else { return }
        flushScroll()
        answeredPrompt = prompt
        refusal = nil
        let sent = send(.answerTabPermission(taskID: taskID, tabID: tabID, prompt: prompt, answer: answer)) { [weak self] response in
            guard let self, !response.ok else { return }
            let gone = response.error?.code == .notFound
            if !gone, self.answeredPrompt == prompt { self.answeredPrompt = nil }
            self.refuse(taskID, gone ? .permissionGone : .refused(response.error))
        }
        if !sent { answeredPrompt = nil }
    }

    func fillCode(_ text: String) -> Bool {
        guard let taskID, let tabID, let requestID = watchedTab?.requestId, !requestID.isEmpty, !spentCodes.contains(requestID),
              MobileHandoffCode.canSend(text, pageShown: isPageShown, connected: isConnected(), sending: isSendingCode),
              let code = RemoteOneTimeCode.normalized(text) else { return false }
        flushScroll()
        isSendingCode = true
        refusal = nil
        let sent = send(.fillCode(taskID: taskID, requestID: requestID, tabID: tabID, code: code)) { [weak self] response in
            guard let self else { return }
            self.isSendingCode = false
            let outcome = MobileHandoffCode.outcome(response)
            if outcome.closesField { self.spentCodes.insert(requestID) }
            switch outcome {
            case .taken: break
            case .notTaken: self.refuse(taskID, .codeNotTaken)
            case .gone: self.refuse(taskID, .codeGone)
            case let .retry(error): self.refuse(taskID, .refused(error))
            }
        }
        if !sent { isSendingCode = false }
        return sent
    }

    private func refuse(_ taskID: String, _ refusal: Refusal) {
        if self.taskID == taskID { self.refusal = refusal }
    }

    @discardableResult
    private func send(_ request: RemoteRequest, onResponse: ((RemoteResponse) -> Void)? = nil) -> Bool {
        guard isConnected() else { return false }
        let connection = connection
        transport(request) { [weak self] response in
            guard let self, self.connection == connection else { return }
            onResponse?(response)
        }
        return true
    }

    nonisolated static func textParts(_ text: String) -> [String] {
        var parts: [String] = []
        var part = ""
        var characters = 0
        var bytes = 0
        for character in text {
            let size = character.utf8.count
            if characters == RemoteProtocol.maxTabInputCharacters || bytes + size > RemoteProtocol.maxTabInputBytes, !part.isEmpty {
                parts.append(part)
                part = ""
                characters = 0
                bytes = 0
            }
            part.append(character)
            characters += 1
            bytes += size
        }
        if !part.isEmpty { parts.append(part) }
        return parts
    }
}

struct TypedText {
    enum Typed: Equatable {
        case text(String)
        case backspace
    }

    private var sent = ""

    mutating func changed(_ text: String, composingFrom start: Int? = nil, composesInPlace: Bool = false) -> [Typed] {
        if let start, start < text.utf16.count {
            let index = String.Index(utf16Offset: max(0, start), in: text)
            let committed = String(text[..<index])
            guard committed.count > sent.count, committed.hasPrefix(sent) else { return [] }
            let added = String(committed.dropFirst(sent.count))
            sent = committed
            return [.text(added)]
        }
        let common = zip(sent, text).prefix { $0 == $1 }.count
        var typed = [Typed](repeating: .backspace, count: sent.count - common)
        var added = String(text.dropFirst(common))
        var page = text
        if composesInPlace, let last = added.last, Self.isHangul(last) {
            added.removeLast()
            page.removeLast()
        }
        if !added.isEmpty { typed.append(.text(added)) }
        sent = page
        return typed
    }

    mutating func reset() {
        sent = ""
    }

    static func isHangul(_ character: Character) -> Bool {
        character.unicodeScalars.contains {
            (0x1100...0x11FF).contains($0.value) || (0x3130...0x318F).contains($0.value)
                || (0xA960...0xA97F).contains($0.value) || (0xAC00...0xD7A3).contains($0.value)
                || (0xD7B0...0xD7FF).contains($0.value)
        }
    }
}
