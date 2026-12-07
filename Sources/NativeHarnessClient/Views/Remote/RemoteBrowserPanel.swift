import AppKit
import ImageIO
import SwiftUI
import YardletRemote

struct RemoteBrowserPanel: View {
    let model: RemoteHostModel
    @Environment(\.workSurfaceNavigation) private var navigation
    @State private var address = ""
    @State private var submittedAddress = false
    @FocusState private var addressFocused: Bool
    private var browser: RemoteBrowserModel { model.browser }

    var body: some View {
        VStack(spacing: 0) {
            header
            toolbar
            bars
            page
        }
        .background(ParityTheme.canvas)
        .onChange(of: browser.watchedTab?.url, initial: true) { _, url in
            if !addressFocused { address = url ?? "" }
        }
        .onChange(of: addressFocused) { _, focused in
            if !focused {
                if !submittedAddress { address = browser.watchedTab?.url ?? "" }
                submittedAddress = false
            }
        }
    }

    private var header: some View {
        WorkSurfaceHeader(title: browser.watchedTab.map { BrowserTabTitle.make(pageTitle: $0.title ?? "", address: $0.url) }
            ?? L10n.string("Browser"), systemName: "globe", isLoading: browser.watchedTab?.loading == true,
            onClose: {
                if let tabID = browser.tabID { browser.closeTab(tabID) }
                else { browser.hide() }
            }) {
                if browser.watchedTab?.agentDriving == true {
                    Label(L10n.string("Agent"), systemImage: "sparkles")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tint)
                        .help(L10n.string("The agent is using this browser"))
                        .accessibilityLabel(L10n.string("The agent is using this browser"))
                }
            }
            .environment(\.workSurfaceNavigation, navigation ?? browser.surfaceNavigation)
    }

    private var toolbar: some View {
        let tab = browser.watchedTab
        return HStack(spacing: 6) {
            HStack(spacing: 2) {
                ParityIconButton(systemName: "chevron.left", help: L10n.string("Back")) { navigate("back") }
                    .disabled(tab?.canGoBack != true)
                ParityIconButton(systemName: "chevron.right", help: L10n.string("Forward")) { navigate("forward") }
                    .disabled(tab?.canGoForward != true)
                ParityIconButton(systemName: "arrow.clockwise", help: L10n.string("Reload")) { navigate("reload") }
                    .disabled(tab == nil)
            }
            TextField(L10n.string("Search or enter address"), text: $address)
                .textFieldStyle(.plain)
                .font(.callout.monospaced()).fontDesign(nil)
                .focused($addressFocused)
                .disabled(!browser.canControlTabs)
                .onSubmit { submittedAddress = true; browser.openAddress(address); addressFocused = false }
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, minHeight: 30, maxHeight: 30, alignment: .leading)
                .background(ParityTheme.subtleFill, in: RoundedRectangle(cornerRadius: 7))
                .overlay { RoundedRectangle(cornerRadius: 7).stroke(ParityTheme.separator) }
                .help(tab?.url ?? "")
            ParityHeaderMenu(systemName: browser.viewportMode.systemImage, help: L10n.string("Page Size")) {
                Picker(L10n.string("Page Size"), selection: Binding(get: { browser.viewportMode },
                                                                    set: { browser.viewportMode = $0 })) {
                    ForEach(RemoteTabViewportMode.allCases, id: \.self) { mode in
                        Label(mode.title, systemImage: mode.systemImage).tag(mode)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
            .accessibilityValue(browser.viewportMode.title)
        }
        .padding(.horizontal, 10)
        .frame(height: 40)
        .background(ParityTheme.canvas)
        .overlay(alignment: .bottom) { Rectangle().fill(ParityTheme.separator).frame(height: 1) }
    }

    private func navigate(_ action: String) {
        browser.input(RemoteTabInput(kind: .navigate, action: action))
    }

    @ViewBuilder
    private var bars: some View {
        if let tab = browser.watchedTab, let requestID = tab.requestId, let taskID = browser.taskID {
            BrowserHandoffBar(reason: tab.reason ?? "", decline: {
                model.send(.answerHandoff(taskID: taskID, requestID: requestID, answer: .decline))
            }, done: {
                model.send(.answerHandoff(taskID: taskID, requestID: requestID, answer: .done))
            })
        }
        if let permission = browser.shownPermission {
            let prompt = BrowserPermissionPrompt(id: permission.prompt, origin: permission.origin,
                                                 permissions: permission.permissions)
            BrowserPermissionBar(text: BrowserPermissionBar.text(prompt, host: model.name)) {
                browser.answerPermission(RemoteTabPermissionAnswer($0))
            }
        }
        if let tab = browser.watchedTab, tab.requestId == nil,
           let waiting = tab.waiting.flatMap(BrowserPersonWait.Kind.init(rawValue:)),
           waiting != .permission || !browser.answersPermissions || tab.permission == nil {
            noticeBar(L10n.format("%@. Answer it on %@.",
                                  BrowserPersonWaitText.describe(BrowserPersonWait(kind: waiting, id: ""),
                                                                 site: tab.url.flatMap { URL(string: $0)?.host() }),
                                  model.name), systemImage: "hand.raised")
        }
        if let refusal = browser.refusal {
            noticeBar(refusal, systemImage: "exclamationmark.circle") { browser.refusal = nil }
        }
    }

    private func noticeBar(_ text: String, systemImage: String, close: (() -> Void)? = nil) -> some View {
        HStack(spacing: 8) {
            Label(text, systemImage: systemImage)
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if let close { ParityIconButton(systemName: "xmark", help: L10n.string("Close"), action: close) }
        }
        .padding(.leading, 10).padding(.trailing, 4).padding(.vertical, close == nil ? 8 : 3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ParityTheme.subtleFill)
        .background(.background)
        .overlay(alignment: .bottom) { Rectangle().fill(ParityTheme.separator).frame(height: 1) }
    }

    @ViewBuilder
    private var page: some View {
        if browser.isListed, browser.tabs.isEmpty {
            placeholder(systemName: "globe", title: L10n.string("No browser tabs"),
                        detail: L10n.format("This task's browser tabs on %@ show here.", model.name))
        } else if browser.watchedTab?.url == "file://" {
            placeholder(systemName: "doc", title: L10n.format("This page shows only on %@.", model.name),
                        detail: L10n.string("It is a file outside this task's folders."))
        } else {
            ZStack {
                RemoteBrowserPage(browser: browser, hostName: model.name)
                if browser.frame == nil { ProgressView().controlSize(.small) }
                RemoteViewportHUD(note: browser.viewportNote)
                if browser.isAgentHolding {
                    BrowserAgentHoldOverlay(heldPresses: browser.heldPresses) { browser.takeControl() }
                        .disabled(!model.isConnected)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func placeholder(systemName: String, title: String, detail: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: systemName)
                .font(.system(size: 22))
                .foregroundStyle(.tertiary)
            Text(title)
                .font(.callout.weight(.semibold))
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension RemoteTabViewportMode {
    var title: String {
        switch self {
        case .auto: L10n.string("Auto Fit")
        case .mobile: L10n.string("Mobile")
        case .desktop: L10n.string("Desktop")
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

private struct RemoteViewportHUD: View {
    let note: RemoteTabViewportNote?
    @State private var shown: RemoteTabViewportNote?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack {
            if let shown {
                Text(verbatim: "\(shown.width) × \(shown.height) · "
                     + (shown.mobile ? L10n.string("Mobile") : L10n.string("Desktop")))
                    .font(.callout.weight(.medium).monospacedDigit())
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.regularMaterial, in: Capsule(style: .continuous))
                    .overlay { Capsule(style: .continuous).strokeBorder(ParityTheme.separator) }
                    .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
                    .transition(.opacity)
            }
        }
        .padding(.top, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: note, initial: true) { _, note in
            withAnimation(reduceMotion ? nil : .easeOut(duration: note == nil ? 0.25 : 0.12)) { shown = note }
        }
    }
}

extension RemoteBrowserModel {
    func surfaceTabs(for taskID: String) -> [WorkSurfaceTab] {
        tabs(for: taskID).map { tab in
            WorkSurfaceTab(id: "browser:" + tab.tabId,
                           title: BrowserTabTitle.make(pageTitle: tab.title ?? "", address: tab.url),
                           systemName: "globe", isClosable: canControlTabs,
                           isLoading: tab.loading == true,
                           waitNote: tab.waiting.flatMap(BrowserPersonWait.Kind.init(rawValue:)).map {
                               BrowserPersonWaitText.describe(BrowserPersonWait(kind: $0, id: ""),
                                                              site: tab.url.flatMap { URL(string: $0)?.host() })
                           })
        }
    }

    func selectSurfaceTab(_ id: String, taskID: String) {
        guard id.hasPrefix("browser:") else { return }
        let tabID = String(id.dropFirst("browser:".count))
        if self.taskID == taskID { select(tabID) }
        else { show(taskID: taskID, tabID: tabID) }
    }

    func closeSurfaceTab(_ id: String, taskID: String) {
        guard id.hasPrefix("browser:") else { return }
        closeTabs([String(id.dropFirst("browser:".count))], in: taskID)
    }

    func closeSurfaceTabs(_ ids: [String], taskID: String) {
        closeTabs(ids.filter { $0.hasPrefix("browser:") }.map { String($0.dropFirst("browser:".count)) }, in: taskID)
    }

    func newSurfaceTab(taskID: String) {
        if self.taskID != taskID { show(taskID: taskID) }
        openAddress("about:blank", inNewTab: true)
    }

    var surfaceNavigation: WorkSurfaceNavigation {
        let task = taskID
        return WorkSurfaceNavigation(tabs: task.map { surfaceTabs(for: $0) } ?? [],
            activeID: tabID.map { "browser:" + $0 }, choices: [],
            select: { [weak self] id in if let task { self?.selectSurfaceTab(id, taskID: task) } },
            open: { _ in },
            closeTab: { [weak self] id in if let task { self?.closeSurfaceTab(id, taskID: task) } },
            closeTabs: { [weak self] ids in if let task { self?.closeSurfaceTabs(ids, taskID: task) } },
            closePanel: { [weak self] in self?.hide() },
            newTab: canControlTabs && task != nil ? WorkSurfaceNewTab(help: L10n.string("New tab"), action: { [weak self] in
                if let task { self?.newSurfaceTab(taskID: task) }
            }) : nil)
    }
}

private struct RemoteBrowserPage: NSViewRepresentable {
    let browser: RemoteBrowserModel
    let hostName: String

    func makeNSView(context: Context) -> RemoteBrowserPageView {
        let view = RemoteBrowserPageView()
        view.browser = browser
        return view
    }

    func updateNSView(_ view: RemoteBrowserPageView, context: Context) {
        view.browser = browser
        view.hostName = hostName
        view.show(browser.frame)
        view.passwordField = browser.watchedTab?.passwordField == true
        view.isInputHeld = browser.isAgentHolding
    }

    static func dismantleNSView(_ view: RemoteBrowserPageView, coordinator: ()) {
        view.passwordField = false
        view.show(nil)
    }
}

@MainActor
final class RemoteBrowserPageView: NSView, @preconcurrency NSTextInputClient, NSMenuItemValidation {
    weak var browser: RemoteBrowserModel? {
        didSet { if browser !== oldValue { reportPanelSize() } }
    }
    var hostName = ""
    var isInputHeld = false {
        didSet {
            guard isInputHeld, !oldValue, hasMarkedText() else { return }
            inputContext?.discardMarkedText()
            setComposing(NSAttributedString())
        }
    }

    var passwordField = false {
        didSet { if passwordField != oldValue { updateSecureInput() } }
    }
    var secureInput: any BrowserSecureInputSystem = BrowserSecureInput.system

    private let pageLayer = CALayer()
    private let edgeLayer = CALayer()
    private let composing = NSTextField(labelWithString: "")
    private var requestedFrame: Int?
    private var decodeOrder: UInt64 = 0
    private var appliedDecodeOrder: UInt64 = 0
    private var decodeTask: Task<Void, Never>?
    private var pictureSize: CGSize = .zero
    private var marked = NSAttributedString()
    private var lastPoint: NSPoint?
    private var dragStart: NSPoint?
    private var isDragging = false
    private var lastMoveAt = Date.distantPast
    private var isInSecureInputState = false
    private var keyObservers: [NSObjectProtocol] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(edgeLayer)
        layer?.addSublayer(pageLayer)
        edgeLayer.opacity = 0.55
        pageLayer.contentsGravity = .resize
        pageLayer.magnificationFilter = .linear
        pageLayer.minificationFilter = .trilinear
        composing.isHidden = true
        composing.font = .systemFont(ofSize: 15)
        composing.drawsBackground = true
        composing.backgroundColor = .textBackgroundColor
        composing.wantsLayer = true
        composing.layer?.cornerRadius = 4
        addSubview(composing)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func accessibilityLabel() -> String? {
        L10n.format("Browser page on %@", hostName)
    }

    func show(_ frame: RemoteBrowserModel.Frame?) {
        guard let frame else {
            decodeTask?.cancel()
            decodeTask = nil
            decodeOrder &+= 1
            appliedDecodeOrder = decodeOrder
            requestedFrame = nil
            pageLayer.contents = nil
            edgeLayer.backgroundColor = nil
            pictureSize = .zero
            return
        }
        guard frame.number != requestedFrame else { return }
        requestedFrame = frame.number
        decodeTask?.cancel()
        decodeOrder &+= 1
        let order = decodeOrder
        let data = frame.image
        let viewportSize = CGSize(width: frame.viewportWidth, height: frame.viewportHeight)
        let frameNumber = frame.number
        decodeTask = Task { [weak self] in
            let decoded = await Self.decodeImage(data)
            guard !Task.isCancelled, let self, order > self.appliedDecodeOrder,
                  self.requestedFrame == frameNumber else { return }
            self.appliedDecodeOrder = order
            guard let (image, edge) = decoded else { return }
            let resized = self.pageLayer.contents != nil && self.pictureSize != .zero && self.pictureSize != viewportSize
            let motion = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if resized, motion { self.fadeOutgoingPicture() }
            self.pageLayer.contents = image
            self.pictureSize = viewportSize
            self.layoutPicture()
            CATransaction.commit()
            guard self.edgeLayer.backgroundColor != edge else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(!motion || self.edgeLayer.backgroundColor == nil)
            CATransaction.setAnimationDuration(0.12)
            self.edgeLayer.backgroundColor = edge
            CATransaction.commit()
        }
    }

    private func fadeOutgoingPicture() {
        let outgoing = CALayer()
        outgoing.contents = pageLayer.contents
        outgoing.contentsGravity = .resize
        outgoing.frame = pageLayer.frame
        layer?.insertSublayer(outgoing, above: pageLayer)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = 0.12
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        outgoing.opacity = 0
        CATransaction.setCompletionBlock { outgoing.removeFromSuperlayer() }
        outgoing.add(fade, forKey: "opacity")
    }

    nonisolated static func edgeColor(of image: CGImage) -> CGColor? {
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
        return CGColor(srgbRed: CGFloat(sum.red) / count, green: CGFloat(sum.green) / count, blue: CGFloat(sum.blue) / count,
                       alpha: 1)
    }

    nonisolated private static func decodeImage(_ data: Data) async -> (CGImage, CGColor?)? {
        let worker = Task.detached(priority: .userInitiated) { () -> (CGImage, CGColor?)? in
            guard !Task.isCancelled,
                  let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            let options: [CFString: Any] = [kCGImageSourceShouldCacheImmediately: true]
            guard let image = CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary) else { return nil }
            return (image, edgeColor(of: image))
        }
        return await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layoutPicture()
        CATransaction.commit()
        reportPanelSize()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        reportPanelSize()
    }

    private func reportPanelSize() {
        guard let window, !bounds.isEmpty else { return }
        browser?.setPanelSize(width: bounds.width, height: bounds.height, scale: window.backingScaleFactor)
    }

    private var pictureRect: CGRect {
        guard pictureSize.width > 0, pictureSize.height > 0, bounds.width > 0 else { return .zero }
        let fit = min(bounds.width / pictureSize.width, bounds.height / pictureSize.height)
        let size = CGSize(width: pictureSize.width * fit, height: pictureSize.height * fit)
        return CGRect(x: (bounds.width - size.width) / 2, y: 0, width: size.width, height: size.height)
    }

    private func layoutPicture() {
        pageLayer.frame = pictureRect
        edgeLayer.frame = bounds
    }

    private func pagePoint(_ point: NSPoint) -> (x: Double, y: Double)? {
        let rect = pictureRect
        guard rect.width > 0, rect.contains(point) else { return nil }
        return browser?.pagePoint(x: point.x - rect.minX, y: point.y - rect.minY, drawnWidth: rect.width)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        dragStart = point
        isDragging = false
        lastPoint = point
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let start = dragStart, let page = pagePoint(point) else { return }
        if !isDragging {
            guard hypot(point.x - start.x, point.y - start.y) > 3, let from = pagePoint(start) else { return }
            isDragging = true
            browser?.input(RemoteTabInput(kind: .mouse, x: from.x, y: from.y, action: "down", modifiers: Self.modifiers(event)))
        }
        guard Date().timeIntervalSince(lastMoveAt) > 0.05 else { return }
        lastMoveAt = Date()
        browser?.input(RemoteTabInput(kind: .mouse, x: page.x, y: page.y, button: "left", action: "move"))
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        defer {
            dragStart = nil
            isDragging = false
        }
        if isDragging {
            let page = pagePoint(point) ?? pagePoint(lastPoint ?? point)
            if let page { browser?.input(RemoteTabInput(kind: .mouse, x: page.x, y: page.y, action: "up")) }
        } else if let page = pagePoint(point) {
            browser?.input(.click(x: page.x, y: page.y, clickCount: event.clickCount > 1 ? min(event.clickCount, 3) : nil,
                                  modifiers: Self.modifiers(event)))
        }
    }

    override func scrollWheel(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let page = pagePoint(point), let factor = browser?.pagePoint(x: 1, y: 1, drawnWidth: pictureRect.width)?.x else {
            return
        }
        let lines: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 40
        browser?.scroll(x: page.x, y: page.y, deltaX: -event.scrollingDeltaX * lines * factor,
                        deltaY: -event.scrollingDeltaY * lines * factor)
    }

    private static func modifiers(_ event: NSEvent) -> [String]? {
        var names: [String] = []
        if event.modifierFlags.contains(.shift) { names.append("shift") }
        if event.modifierFlags.contains(.control) { names.append("control") }
        if event.modifierFlags.contains(.option) { names.append("alt") }
        if event.modifierFlags.contains(.command) { names.append("meta") }
        return names.isEmpty ? nil : names
    }

    override func keyDown(with event: NSEvent) {
        let key = MacShortcutEvent(event)
        let editing: [MacShortcut] = [.browserPaste, .browserSelectAll, .browserUndo, .browserRedo, .browserCopy, .browserCut]
        if let command = editing.first(where: { $0.matches(key) }), !command.isCustomized || !hasMarkedText() {
            switch command {
            case .browserPaste:
                if let text = NSPasteboard.general.string(forType: .string), !text.isEmpty {
                    browser?.input(.text(String(text.prefix(RemoteProtocol.maxTabInputCharacters))))
                }
            case .browserSelectAll, .browserUndo, .browserRedo:
                let shift = command == .browserRedo || (command == .browserSelectAll && !command.isCustomized && event.modifierFlags.contains(.shift))
                browser?.input(.key((shift ? "Shift+Meta+" : "Meta+") + String(command.definition.key.character)))
            case .browserCopy, .browserCut:
                guard browser?.copiesFromPage == true, command.isCustomized || event.modifierFlags.isDisjoint(with: [.shift, .option, .control]) else {
                    return super.keyDown(with: event)
                }
                browser?.copy(cut: command == .browserCut)
            default:
                super.keyDown(with: event)
            }
            return
        }
        if event.modifierFlags.contains(.command) { super.keyDown(with: event); return }
        if isInputHeld {
            browser?.noteHeldKey()
            return
        }
        if inputContext?.handleEvent(event) != true { interpretKeyEvents([event]) }
    }

    @objc func copy(_ sender: Any?) {
        browser?.copy()
    }

    @objc func cut(_ sender: Any?) {
        browser?.copy(cut: true)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(copy(_:)), #selector(cut(_:)): browser?.copiesFromPage == true && browser?.tabID != nil
        default: true
        }
    }

    override func doCommand(by selector: Selector) {
        guard let key = Self.keys[NSStringFromSelector(selector)] else { return }
        browser?.input(.key(key))
    }

    private static let keys: [String: String] = [
        "insertNewline:": "Enter", "insertNewlineIgnoringFieldEditor:": "Enter", "insertLineBreak:": "Shift+Enter",
        "insertTab:": "Tab", "insertBacktab:": "Shift+Tab", "cancelOperation:": "Escape",
        "deleteBackward:": "Backspace", "deleteForward:": "Delete", "deleteWordBackward:": "Alt+Backspace",
        "deleteToBeginningOfLine:": "Meta+Backspace",
        "moveLeft:": "ArrowLeft", "moveRight:": "ArrowRight", "moveUp:": "ArrowUp", "moveDown:": "ArrowDown",
        "moveWordLeft:": "Alt+ArrowLeft", "moveWordRight:": "Alt+ArrowRight",
        "moveToBeginningOfLine:": "Meta+ArrowLeft", "moveToLeftEndOfLine:": "Meta+ArrowLeft",
        "moveToEndOfLine:": "Meta+ArrowRight", "moveToRightEndOfLine:": "Meta+ArrowRight",
        "moveLeftAndModifySelection:": "Shift+ArrowLeft", "moveRightAndModifySelection:": "Shift+ArrowRight",
        "moveUpAndModifySelection:": "Shift+ArrowUp", "moveDownAndModifySelection:": "Shift+ArrowDown",
        "scrollPageUp:": "PageUp", "pageUp:": "PageUp", "scrollPageDown:": "PageDown", "pageDown:": "PageDown",
        "scrollToBeginningOfDocument:": "Home", "moveToBeginningOfDocument:": "Home",
        "scrollToEndOfDocument:": "End", "moveToEndOfDocument:": "End"
    ]

    func insertText(_ string: Any, replacementRange: NSRange) {
        let text = (string as? NSAttributedString)?.string ?? string as? String ?? ""
        setComposing(NSAttributedString())
        guard !text.isEmpty else { return }
        browser?.input(.text(String(text.prefix(RemoteProtocol.maxTabInputCharacters))))
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        setComposing((string as? NSAttributedString) ?? NSAttributedString(string: string as? String ?? ""))
    }

    func unmarkText() {
        let text = marked.string
        setComposing(NSAttributedString())
        if !text.isEmpty { browser?.input(.text(text)) }
    }

    func hasMarkedText() -> Bool { marked.length > 0 }

    func markedRange() -> NSRange {
        marked.length > 0 ? NSRange(location: 0, length: marked.length) : NSRange(location: NSNotFound, length: 0)
    }

    func selectedRange() -> NSRange { NSRange(location: marked.length, length: 0) }

    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }

    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }

    func characterIndex(for point: NSPoint) -> Int { NSNotFound }

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        let rect = composing.isHidden ? NSRect(origin: lastPoint ?? .zero, size: NSSize(width: 1, height: 18)) : composing.frame
        return window?.convertToScreen(convert(rect, to: nil)) ?? rect
    }

    private func setComposing(_ text: NSAttributedString) {
        marked = text
        composing.stringValue = text.string
        composing.isHidden = text.length == 0
        guard text.length > 0 else { return }
        composing.sizeToFit()
        let origin = lastPoint ?? NSPoint(x: 12, y: 12)
        composing.frame.origin = NSPoint(x: min(origin.x, max(0, bounds.width - composing.frame.width)), y: origin.y + 12)
    }

    override func becomeFirstResponder() -> Bool {
        updateSecureInput(hasKeyboard: true)
        return true
    }

    override func resignFirstResponder() -> Bool {
        setComposing(NSAttributedString())
        updateSecureInput(hasKeyboard: false)
        return true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        keyObservers.forEach(NotificationCenter.default.removeObserver)
        keyObservers = []
        if let window {
            for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
                keyObservers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.updateSecureInput() }
                })
            }
        }
        reportPanelSize()
        updateSecureInput()
    }

    private func updateSecureInput(hasKeyboard: Bool? = nil) {
        let secure = passwordField && (hasKeyboard ?? (window?.firstResponder === self))
            && window.map(secureInput.isKeyWindow) == true
        guard secure != isInSecureInputState else { return }
        isInSecureInputState = secure
        if secure {
            secureInput.setSecureEventInput(true)
            secureInput.setRomanInputSourcesOnly(true, in: inputContext)
        } else {
            secureInput.setRomanInputSourcesOnly(false, in: inputContext)
            secureInput.setSecureEventInput(false)
        }
    }
}
