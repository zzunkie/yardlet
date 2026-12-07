import AppKit
import IOSurface
import QuartzCore

@MainActor
protocol BrowserAccessibilitySource: AnyObject {
    func accessibilityChildren(for view: BrowserHostView) -> [Any]
    func accessibilityHitTest(_ point: NSPoint, in view: BrowserHostView) -> Any?
    func accessibilityFocusedElement(in view: BrowserHostView) -> Any?
    func accessibilityLabel(for view: BrowserHostView) -> String?
}

extension BrowserAccessibilitySource {
    func accessibilityHitTest(_ point: NSPoint, in view: BrowserHostView) -> Any? { nil }
    func accessibilityFocusedElement(in view: BrowserHostView) -> Any? { nil }
    func accessibilityLabel(for view: BrowserHostView) -> String? { nil }
}

enum BrowserPanelShortcut: Equatable {
    case find, findNext, findPrevious, focusAddress, reload, reloadIgnoringCache, print, back, forward, devTools
    case newTab, closeTab, reopenClosedTab, nextTab, previousTab
    case selectTab(Int)
}

struct BrowserPanelMenuItem {
    var title: String
    var children: [BrowserPanelMenuItem]?
    var action: (() -> Void)?

    init(_ title: String, children: [BrowserPanelMenuItem]? = nil, action: (() -> Void)? = nil) {
        self.title = title
        self.children = children
        self.action = action
    }
}

struct BrowserPanelMenuItems {
    var leading: [BrowserPanelMenuItem] = []
    var following: [BrowserPanelMenuItem] = []
    var trailing: [BrowserPanelMenuItem] = []
    var last: [BrowserPanelMenuItem] = []
}

enum BrowserPageMenuAction: Equatable {
    case openLinkInNewTab(String)
    case copyLinkAddress(String)
    case openImageInNewTab(String)
    case saveImage(String)
    case copyImage(String)
    case searchWeb(String)

    static let searchTitleLength = 32

    static func actions(for menu: BrowserContextMenu, pageURL: String?) -> [BrowserPageMenuAction] {
        var actions: [BrowserPageMenuAction] = []
        if let link = menu.linkURL, mayOpen(link, image: false, from: pageURL) {
            actions += [.openLinkInNewTab(link), .copyLinkAddress(link)]
        }
        if menu.isImage == true, let image = menu.sourceURL, mayOpen(image, image: true, from: pageURL) {
            actions += [.openImageInNewTab(image), .saveImage(image), .copyImage(image)]
        }
        let selection = (menu.selectionText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !selection.isEmpty {
            actions.append(.searchWeb(selection))
        }
        return actions
    }

    static func mayOpen(_ url: String, image: Bool, from pageURL: String?) -> Bool {
        switch scheme(of: url) {
        case "http", "https": true
        case "data": image
        case "file": scheme(of: pageURL ?? "") == "file"
        default: false
        }
    }

    private static func scheme(of url: String) -> String? {
        guard let colon = url.firstIndex(of: ":") else { return nil }
        let scheme = url[..<colon]
        guard let first = scheme.first, first.isASCII, first.isLetter,
              scheme.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+-.".contains($0)) }) else { return nil }
        return scheme.lowercased()
    }

    var value: String {
        switch self {
        case .openLinkInNewTab(let value), .copyLinkAddress(let value), .openImageInNewTab(let value), .saveImage(let value),
             .copyImage(let value), .searchWeb(let value):
            value
        }
    }

    func mayRun(from pageURL: String?) -> Bool {
        switch self {
        case .openLinkInNewTab(let url), .copyLinkAddress(let url): Self.mayOpen(url, image: false, from: pageURL)
        case .openImageInNewTab(let url), .saveImage(let url), .copyImage(let url): Self.mayOpen(url, image: true, from: pageURL)
        case .searchWeb: true
        }
    }

    var title: String {
        switch self {
        case .openLinkInNewTab: L10n.string("Open Link in New Tab")
        case .copyLinkAddress: L10n.string("Copy Link Address")
        case .openImageInNewTab: L10n.string("Open Image in New Tab")
        case .saveImage: L10n.string("Save Image As…")
        case .copyImage: L10n.string("Copy Image")
        case .searchWeb(let text):
            L10n.format("Search Google for “%@”", Self.shortened(text))
        }
    }

    static func shortened(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.count > searchTitleLength ? String(line.prefix(searchTitleLength)) + "…" : line
    }
}

private final class BrowserPanelMenuAction {
    let perform: () -> Void
    init(_ perform: @escaping () -> Void) { self.perform = perform }
}

enum BrowserContextMenuEntry: Equatable {
    case page(BrowserContextMenuItem)
    case reload
    case separator

    enum Command {
        static let back = 100, forward = 101, reload = 102, print = 131, viewSource = 132
    }

    static func entries(for menu: BrowserContextMenu) -> [BrowserContextMenuEntry] {
        let onPage = menu.linkURL == nil && menu.isImage != true && menu.selectionText == nil
        let pageOnly: Set<Int> = [Command.back, Command.forward, Command.reload, Command.print]
        let hasReload = menu.items.contains { $0.commandID == Command.reload }
        var entries: [BrowserContextMenuEntry] = []
        for item in menu.items {
            guard let id = item.commandID else {
                if let last = entries.last, last != .separator { entries.append(.separator) }
                continue
            }
            if id == Command.viewSource || (!onPage && pageOnly.contains(id)) { continue }
            var shown = item
            shown.children = item.children.map { children in children.filter { $0.commandID != Command.viewSource } }
            entries.append(.page(shown))
            if id == Command.forward && !hasReload { entries.append(.reload) }
        }
        while entries.last == .separator { entries.removeLast() }
        while entries.first == .separator { entries.removeFirst() }
        return entries
    }
}

@MainActor
final class BrowserHostView: NSView, @preconcurrency NSTextInputClient, MouseHistoryNavigating {
    var tabID: BrowserTabID? {
        didSet {
            guard tabID != oldValue else { return }
            isPasswordFieldFocused = false
            agentCursor?.hide()
        }
    }
    var sendCommand: ((BrowserHostCommand) -> Void)?
    var surfaceProvider: ((UInt64) -> IOSurfaceRef?)?
    var onViewportChange: ((BrowserViewport) -> Void)?
    var onOcclusionChange: ((Bool) -> Void)?
    var onKeyboardChange: ((Bool) -> Void)?
    var onWindowChange: (() -> Void)?
    var onShortcut: ((BrowserPanelShortcut) -> Void)?
    var panelControlHasKeyboard: (() -> Bool)?
    var shortcutPreferences = MacShortcutPreferences.shared
    var onEscape: (() -> Bool)?
    weak var accessibilitySource: BrowserAccessibilitySource?
    var isInputHeld = false {
        didSet {
            guard isInputHeld, !oldValue, hasMarkedText() else { return }
            inputContext?.discardMarkedText()
            markedText = ""
        }
    }
    var onHeldKey: (() -> Void)?

    private let pageLayer = CALayer()
    private let contentLayer = CALayer()
    private let popupLayer = CALayer()
    let frameDisplay: BrowserFrameDisplay
    private(set) var popupRect: BrowserRect?
    var viewSurface: IOSurfaceRef? { frameDisplay.currentSurface }
    private(set) var popupSurface: IOSurfaceRef?
    private var cursor = NSCursor.arrow
    private var compositionRects: [BrowserRect] = []
    private var trackingArea: NSTrackingArea?
    private var lastViewport: BrowserViewport?
    private var lastOcclusion: Bool?
    private var windowObservers: [any NSObjectProtocol] = []
    private var pinchAccumulator: CGFloat = 0
    private var dragOperations: BrowserDragOperations = .copy

    private var markedText = ""
    private var markedSelection = NSRange(location: 0, length: 0)
    private var isHandlingKeyDown = false
    private var pendingInsertion: String?
    private var pendingComposition: BrowserComposition?
    private var pendingUnmark = false
    private var passedCommand = false

    private var menuCommand: Int?
    private(set) var agentCursor: BrowserAgentCursorOverlay?

    var isPasswordFieldFocused = false {
        didSet { if isPasswordFieldFocused != oldValue { updateSecureInput() } }
    }
    var secureInput: any BrowserSecureInputSystem = BrowserSecureInput.system
    private(set) var isInSecureInputState = false

    override init(frame: NSRect) {
        frameDisplay = BrowserFrameDisplay(layer: contentLayer)
        super.init(frame: frame)
        wantsLayer = true
        clipsToBounds = true
        layer?.backgroundColor = NSColor.white.cgColor
        pageLayer.anchorPoint = .zero
        pageLayer.masksToBounds = true
        pageLayer.backgroundColor = NSColor.white.cgColor
        pageLayer.actions = ["bounds": NSNull(), "position": NSNull(), "transform": NSNull()]
        layer?.addSublayer(pageLayer)
        for sublayer in [contentLayer, popupLayer] {
            sublayer.anchorPoint = .zero
            sublayer.contentsGravity = .topLeft
            sublayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "hidden": NSNull()]
            pageLayer.addSublayer(sublayer)
        }
        popupLayer.isHidden = true
        popupLayer.zPosition = 1
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    func showAgentCue(_ cue: BrowserAgentCue?, zoom: Double = 1) {
        guard let cue else {
            agentCursor?.yield()
            return
        }
        guard !isHiddenOrHasHiddenAncestor, window != nil, bounds.width > 1, bounds.height > 1 else { return }
        let overlay = agentCursor ?? {
            let made = BrowserAgentCursorOverlay()
            layer?.addSublayer(made.layer)
            agentCursor = made
            return made
        }()
        let point = cue.x.flatMap { x in
            cue.y.map { y in viewRect(NSRect(x: x * zoom, y: y * zoom, width: 0, height: 0)).origin }
        }
        overlay.show(cue.action, at: point, in: bounds, appearance: effectiveAppearance,
                     scale: window?.backingScaleFactor ?? 2)
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityRoleDescription() -> String? { L10n.string("Web content") }
    override func accessibilityChildren() -> [Any]? {
        accessibilitySource?.accessibilityChildren(for: self) ?? []
    }
    override func accessibilityLabel() -> String? {
        accessibilitySource?.accessibilityLabel(for: self)
    }
    override func accessibilityHitTest(_ point: NSPoint) -> Any? {
        nonisolated(unsafe) var element: Any?
        MainActor.assumeIsolated { element = accessibilitySource?.accessibilityHitTest(point, in: self) }
        return element ?? self
    }
    override var accessibilityFocusedUIElement: Any? {
        nonisolated(unsafe) var element: Any?
        MainActor.assumeIsolated { element = accessibilitySource?.accessibilityFocusedElement(in: self) }
        return element ?? self
    }

    var emulatedSize: CGSize? {
        didSet {
            guard emulatedSize != oldValue else { return }
            placePage()
            reportViewportIfChanged()
        }
    }

    private(set) var emulatedScale: CGFloat?

    func setEmulation(size: CGSize?, scale: CGFloat? = nil) {
        let sizeChanged = emulatedSize != size
        let scaleChanged = emulatedScale != scale
        guard sizeChanged || scaleChanged else { return }
        emulatedScale = scale
        if scaleChanged { applyScale() }
        if sizeChanged {
            emulatedSize = size
        } else {
            reportViewportIfChanged()
        }
    }

    var viewport: BrowserViewport {
        let scale = emulatedScale ?? window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        var screenX = 0.0, screenY = 0.0
        var screenRectX: Double?, screenRectY: Double?, screenRectW: Double?, screenRectH: Double?
        var availRectX: Double?, availRectY: Double?, availRectW: Double?, availRectH: Double?
        let page = pageFrame
        if let window, let screen = window.screen ?? NSScreen.main {
            let onScreen = window.convertToScreen(convert(CGRect(origin: page.origin, size: bounds.size), to: nil))
            screenX = onScreen.minX
            screenY = screen.frame.maxY - onScreen.maxY
            let sf = screen.frame
            screenRectX = sf.minX
            screenRectY = 0
            screenRectW = sf.width
            screenRectH = sf.height
            let vf = screen.visibleFrame
            availRectX = vf.minX
            availRectY = sf.maxY - vf.maxY
            availRectW = vf.width
            availRectH = vf.height
        }
        let size = emulatedSize ?? bounds.size
        return BrowserViewport(width: max(1, size.width.rounded()), height: max(1, size.height.rounded()),
                               scale: scale, screenX: screenX, screenY: screenY,
                               screenRectX: screenRectX, screenRectY: screenRectY,
                               screenRectW: screenRectW, screenRectH: screenRectH,
                               availableRectX: availRectX, availableRectY: availRectY,
                               availableRectW: availRectW, availableRectH: availRectH,
                               framesPerSecond: window?.screen.map { max(1, $0.maximumFramesPerSecond) })
    }

    var pageFrame: (origin: CGPoint, scale: CGFloat) {
        guard let emulatedSize else { return (.zero, 1) }
        return BrowserViewportEmulation.pageFrame(for: emulatedSize, in: bounds.size)
    }

    func pagePoint(_ point: NSPoint) -> NSPoint {
        let page = pageFrame
        return NSPoint(x: (point.x - page.origin.x) / page.scale, y: (point.y - page.origin.y) / page.scale)
    }

    func viewRect(_ rect: NSRect) -> NSRect {
        let page = pageFrame
        return NSRect(x: page.origin.x + rect.minX * page.scale, y: page.origin.y + rect.minY * page.scale,
                      width: rect.width * page.scale, height: rect.height * page.scale)
    }

    private func placePage() {
        let page = pageFrame
        let size = emulatedSize ?? bounds.size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pageLayer.bounds = CGRect(origin: .zero, size: size)
        pageLayer.position = page.origin
        pageLayer.setAffineTransform(CGAffineTransform(scaleX: page.scale, y: page.scale))
        var backdrop = NSColor.white.cgColor
        var edge: CGColor?
        if emulatedSize != nil {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                backdrop = NSColor.underPageBackgroundColor.cgColor
                edge = NSColor.separatorColor.cgColor
            }
        }
        layer?.backgroundColor = backdrop
        pageLayer.borderColor = edge
        pageLayer.borderWidth = edge == nil ? 0 : 1 / max(page.scale, 0.01)
        CATransaction.commit()
    }

    var isOccluded: Bool {
        guard let window else { return true }
#if DEBUG
        if Self.qaIgnoresWindowOcclusion { return isHiddenOrHasHiddenAncestor }
#endif
        return !window.occlusionState.contains(.visible) || isHiddenOrHasHiddenAncestor
    }

#if DEBUG
    static let qaIgnoresWindowOcclusion = CommandLine.arguments.contains("--ui-fixture-browser-ignore-occlusion")
#endif

    override func layout() {
        super.layout()
        placePage()
        reportViewportIfChanged()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        placePage()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyScale()
        observeWindow()
        reportViewportIfChanged()
        reportOcclusionIfChanged()
        updateSecureInput()
        reportKeyboard()
        onWindowChange?()
    }

    override func viewDidHide() {
        super.viewDidHide()
        reportOcclusionIfChanged()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        reportOcclusionIfChanged()
    }

    private func observeWindow() {
        let center = NotificationCenter.default
        windowObservers.forEach(center.removeObserver)
        windowObservers = []
        guard let window else { return }
        windowObservers.append(center.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window,
                                                  queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reportOcclusionIfChanged() }
        })
        windowObservers.append(center.addObserver(forName: NSWindow.didChangeScreenNotification, object: window,
                                                  queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reportViewportIfChanged() }
        })
        windowObservers.append(center.addObserver(forName: NSWindow.didMoveNotification, object: window,
                                                  queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reportViewportIfChanged() }
        })
        windowObservers.append(center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil,
                                                  queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reportViewportIfChanged() }
        })
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            windowObservers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.updateSecureInput()
                    self?.reportKeyboard()
                }
            })
        }
    }

    private func reportOcclusionIfChanged() {
        let occluded = isOccluded
        guard occluded != lastOcclusion else { return }
        lastOcclusion = occluded
        onOcclusionChange?(occluded)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        applyScale()
        reportViewportIfChanged()
    }

    private func applyScale() {
        let scale = emulatedScale ?? window?.backingScaleFactor ?? 2
        frameDisplay.setScale(scale)
        popupLayer.contentsScale = scale
    }

    func resendViewport() {
        lastViewport = nil
        reportViewportIfChanged()
    }

    private func reportViewportIfChanged() {
        guard window != nil, !bounds.isEmpty else { return }
        let viewport = viewport
        guard viewport != lastViewport else { return }
        lastViewport = viewport
        onViewportChange?(viewport)
        if let tabID { sendCommand?(.resize(tab: tabID, viewport: viewport)) }
    }

    func show(_ frame: BrowserFrame) {
        guard frame.layer == .popup || !frameDisplay.hasShown(frame),
              let surface = surfaceProvider?(frame.surface) else { return }
        guard frame.layer == .popup else { return frameDisplay.show(frame, surface: surface) }
        let scale = window?.backingScaleFactor ?? popupLayer.contentsScale
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        popupLayer.contents = surface
        if let popupRect {
            popupLayer.frame = CGRect(x: popupRect.x, y: popupRect.y,
                                      width: CGFloat(frame.pixelWidth) / scale, height: CGFloat(frame.pixelHeight) / scale)
        }
        popupLayer.isHidden = popupRect == nil
        CATransaction.commit()
        popupSurface = surface
    }

    func setPopup(_ rect: BrowserRect?) {
        popupRect = rect
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let rect {
            popupLayer.frame = CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height)
        } else {
            popupLayer.contents = nil
            popupSurface = nil
        }
        popupLayer.isHidden = rect == nil || popupSurface == nil
        CATransaction.commit()
    }

    func clear() {
        frameDisplay.clear()
        popupLayer.contents = nil
        popupSurface = nil
        popupRect = nil
        toolTip = nil
    }

    func setCompositionBounds(_ rects: [BrowserRect]) {
        compositionRects = rects
    }

    func setTooltip(_ text: String?) {
        toolTip = text
    }

    func setDragOperations(_ raw: Int) {
        dragOperations = BrowserDragOperations(rawValue: raw)
    }

    func setCursor(_ value: BrowserCursor) {
        cursor = switch value {
        case .hand: .pointingHand
        case .text: .iBeam
        case .crosshair: .crosshair
        case .notAllowed: .operationNotAllowed
        case .resizeEast, .resizeWest, .resizeEastWest, .resizeColumn: .resizeLeftRight
        case .resizeNorth, .resizeSouth, .resizeNorthSouth, .resizeRow: .resizeUpDown
        case .grab: .openHand
        case .grabbing, .move: .closedHand
        case .contextMenu: .contextualMenu
        case .copy: .dragCopy
        case .alias: .dragLink
        default: .arrow
        }
        window?.invalidateCursorRects(for: self)
        if let window, bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) {
            cursor.set()
        }
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: cursor)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        finishComposition()
        sendMouse(.down, .left, event)
    }
    override func mouseUp(with event: NSEvent) { sendMouse(.up, .left, event) }
    override func mouseDragged(with event: NSEvent) { sendMouse(.move, nil, event) }
    override func mouseMoved(with event: NSEvent) { sendMouse(.move, nil, event) }
    override func mouseExited(with event: NSEvent) { sendMouse(.leave, nil, event) }
    override func rightMouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        finishComposition()
        sendMouse(.down, .right, event)
    }
    override func rightMouseUp(with event: NSEvent) { sendMouse(.up, .right, event) }
    override func rightMouseDragged(with event: NSEvent) { sendMouse(.move, nil, event) }
    override func otherMouseDown(with event: NSEvent) {
        finishComposition()
        guard MouseNavigationButton(event) == nil else { return }
        sendMouse(.down, .middle, event)
    }
    override func otherMouseUp(with event: NSEvent) {
        switch MouseNavigationButton(event) {
        case .back?: onShortcut?(.back)
        case .forward?: onShortcut?(.forward)
        case nil: sendMouse(.up, .middle, event)
        }
    }
    override func otherMouseDragged(with event: NSEvent) { sendMouse(.move, nil, event) }

    override func scrollWheel(with event: NSEvent) {
        agentCursor?.yield()
        guard let tabID else { return }
        let point = pagePoint(convert(event.locationInWindow, from: nil))
        var deltaX = event.scrollingDeltaX
        var deltaY = event.scrollingDeltaY
        var modifiers = Self.modifiers(event.modifierFlags)
        if event.hasPreciseScrollingDeltas {
            modifiers.insert(.preciseScrolling)
        } else {
            deltaX *= 40
            deltaY *= 40
        }
        guard deltaX != 0 || deltaY != 0 else { return }
        sendCommand?(.wheel(tab: tabID, input: BrowserWheelInput(
            x: point.x, y: point.y, deltaX: deltaX, deltaY: deltaY, modifiers: modifiers
        )))
    }

    override func magnify(with event: NSEvent) {
        guard let tabID else { return }
        if event.phase == .began { pinchAccumulator = 0 }
        pinchAccumulator += event.magnification
        if pinchAccumulator > 0.15 {
            sendCommand?(.zoom(tab: tabID, action: .zoomIn))
            pinchAccumulator = 0
        } else if pinchAccumulator < -0.15 {
            sendCommand?(.zoom(tab: tabID, action: .zoomOut))
            pinchAccumulator = 0
        }
    }

    private func sendMouse(_ kind: BrowserMouseInput.Kind, _ button: BrowserMouseButton?, _ event: NSEvent) {
        if kind != .leave { agentCursor?.yield() }
        guard let tabID else { return }
        let point = pagePoint(convert(event.locationInWindow, from: nil))
        if kind == .down, emulatedSize != nil, let size = emulatedSize,
           !CGRect(origin: .zero, size: size).contains(point) { return }
        var modifiers = Self.modifiers(event.modifierFlags)
        let pressed = NSEvent.pressedMouseButtons
        if kind != .up {
            if pressed & 1 != 0 { modifiers.insert(.leftButton) }
            if pressed & 2 != 0 { modifiers.insert(.rightButton) }
            if pressed & 4 != 0 { modifiers.insert(.middleButton) }
        }
        let clickCount = event.type == .mouseMoved || event.type == .mouseExited ? 0 : event.clickCount
        sendCommand?(.mouse(tab: tabID, input: BrowserMouseInput(
            kind: kind, x: point.x, y: point.y, button: button, clickCount: max(1, clickCount), modifiers: modifiers
        )))
    }

    private func finishComposition() {
        guard hasMarkedText() else { return }
        inputContext?.discardMarkedText()
        guard hasMarkedText() else { return }
        markedText = ""
        if let tabID { sendCommand?(.composition(tab: tabID, composition: .finish(keepSelection: false))) }
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let files = (sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                          options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        guard let tabID, !files.isEmpty, !isInputHeld else { return [] }
        dragOperations = .copy
        sendDrag(.enter, sender, files: files.map { $0.path(percentEncoded: false) }, tab: tabID)
        return .copy
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard let tabID, !isInputHeld else { return [] }
        sendDrag(.over, sender, files: [], tab: tabID)
        if dragOperations.contains(.copy) { return .copy }
        if dragOperations.contains(.link) { return .link }
        if dragOperations.contains(.move) || dragOperations.contains(.generic) { return .generic }
        return []
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        guard let tabID else { return }
        sendCommand?(.drag(tab: tabID, input: BrowserDragInput(phase: .leave, x: 0, y: 0)))
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard let tabID, !isInputHeld else { return false }
        sendDrag(.drop, sender, files: [], tab: tabID)
        return true
    }

    private func sendDrag(_ phase: BrowserDragInput.Phase, _ sender: any NSDraggingInfo, files: [String], tab: BrowserTabID) {
        let point = pagePoint(convert(sender.draggingLocation, from: nil))
        var allowed: BrowserDragOperations = []
        let mask = sender.draggingSourceOperationMask
        if mask.contains(.copy) { allowed.insert(.copy) }
        if mask.contains(.link) { allowed.insert(.link) }
        if mask.contains(.generic) { allowed.insert(.generic) }
        if mask.contains(.move) { allowed.insert(.move) }
        sendCommand?(.drag(tab: tab, input: BrowserDragInput(
            phase: phase, x: point.x, y: point.y, files: files,
            operations: (allowed.isEmpty ? .copy : allowed).rawValue,
            modifiers: Self.modifiers(NSEvent.modifierFlags)
        )))
    }

    var hasKeyboardFocus: Bool { window?.firstResponder === self }

    override func becomeFirstResponder() -> Bool {
        if let tabID { sendCommand?(.focus(tab: tabID, isFocused: true)) }
        updateSecureInput(hasKeyboard: true)
        reportKeyboard(true)
        return true
    }

    override func resignFirstResponder() -> Bool {
        finishComposition()
        if let tabID { sendCommand?(.focus(tab: tabID, isFocused: false)) }
        updateSecureInput(hasKeyboard: false)
        reportKeyboard(false)
        return true
    }

    private func reportKeyboard(_ hasKeyboard: Bool? = nil) {
        onKeyboardChange?((hasKeyboard ?? hasKeyboardFocus) && window?.isKeyWindow == true)
    }

    private func updateSecureInput(hasKeyboard: Bool? = nil) {
        let secure = isPasswordFieldFocused && tabID != nil && (hasKeyboard ?? hasKeyboardFocus)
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

    override func keyDown(with event: NSEvent) {
        agentCursor?.yield()
        if MacShortcut.browserEscape.matches(MacShortcutEvent(event), in: shortcutPreferences), !hasMarkedText(), onEscape?() == true { return }
        if !hasMarkedText(), !shortcutPreferences.snapshot.overrides.isEmpty,
           performPageShortcut(event, customizedOnly: true) { return }
        if isInputHeld {
            onHeldKey?()
            return
        }
        keyDown(event) { [self] in
            if inputContext?.handleEvent(event) != true {
                interpretKeyEvents([event])
            }
        }
    }

    func keyDown(_ event: NSEvent, interpret: () -> Void) {
        guard let tabID else { return }
        let hadMarkedText = hasMarkedText()
        isHandlingKeyDown = true
        pendingInsertion = nil
        pendingComposition = nil
        pendingUnmark = false
        passedCommand = false
        interpret()
        isHandlingKeyDown = false

        let imeConsumed = hadMarkedText || pendingComposition != nil || hasMarkedText()
        var key = Self.keyInput(.rawDown, event)
        if imeConsumed { key.windowsKeyCode = BrowserKeyCodes.inputMethodProcessKey }
        sendCommand?(.key(tab: tabID, input: key))

        if let text = pendingInsertion {
            if imeConsumed || text.utf16.count != 1 {
                sendCommand?(.composition(tab: tabID, composition: .commit(text: text, replacement: nil, relativeCursor: 0)))
            } else {
                var character = Self.keyInput(.character, event)
                character.character = text.utf16.first ?? 0
                sendCommand?(.key(tab: tabID, input: character))
            }
        } else if !imeConsumed, let code = event.characters?.utf16.first, code == 13 || code == 3 || code == 9 {
            var character = Self.keyInput(.character, event)
            character.character = code == 3 ? 13 : code
            sendCommand?(.key(tab: tabID, input: character))
        }
        if let composition = pendingComposition {
            sendCommand?(.composition(tab: tabID, composition: composition))
        } else if pendingUnmark, pendingInsertion == nil {
            sendCommand?(.composition(tab: tabID, composition: .finish(keepSelection: false)))
        }
        if imeConsumed, passedCommand, !hasMarkedText() {
            sendCommand?(.key(tab: tabID, input: Self.keyInput(.rawDown, event)))
            if let code = event.characters?.utf16.first, code == 13 || code == 3 || code == 9 {
                var character = Self.keyInput(.character, event)
                character.character = code == 3 ? 13 : code
                sendCommand?(.key(tab: tabID, input: character))
            }
        }
    }

    override func keyUp(with event: NSEvent) {
        guard let tabID, !hasMarkedText() else { return }
        sendCommand?(.key(tab: tabID, input: Self.keyInput(.up, event)))
    }

    override func flagsChanged(with event: NSEvent) {
        guard let tabID, let modifier = BrowserKeyCodes.modifierKeys[event.keyCode] else { return }
        var input = Self.keyInput(.rawDown, event)
        input.modifiers.insert(modifier.isRight ? .isRight : .isLeft)
        if modifier.flag == .capsLock {
            sendCommand?(.key(tab: tabID, input: input))
            input.kind = .up
            sendCommand?(.key(tab: tabID, input: input))
            return
        }
        input.kind = event.modifierFlags.contains(modifier.flag) ? .rawDown : .up
        sendCommand?(.key(tab: tabID, input: input))
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return super.performKeyEquivalent(with: event) }
        if window?.firstResponder !== self {
            if panelControlHasKeyboard?() == true, let editor = window?.firstResponder as? NSTextView, editor.isFieldEditor,
               !editor.hasMarkedText(), performPageShortcut(event, customizedOnly: false, among: MacShortcut.browserPanelCommands) {
                return true
            }
            return super.performKeyEquivalent(with: event)
        }
        if shortcutPreferences.snapshot.overrides[MacShortcut.browserEscape.id] != nil, !hasMarkedText(), MacShortcut.browserEscape.matches(MacShortcutEvent(event), in: shortcutPreferences),
           onEscape?() == true { return true }
        return performPageShortcut(event, customizedOnly: false) || super.performKeyEquivalent(with: event)
    }

    private func performPageShortcut(_ event: NSEvent, customizedOnly: Bool,
                                     among commands: [MacShortcut] = MacShortcut.browserPageCommands) -> Bool {
        let key = MacShortcutEvent(event)
        let overrides = shortcutPreferences.snapshot.overrides
        switch commands.first(where: {
            (!customizedOnly || overrides[$0.id] != nil) && $0.matches(key, in: shortcutPreferences)
        }) {
        case .browserNext: onShortcut?(.nextTab)
        case .browserPrevious: onShortcut?(.previousTab)
        case let .browserTab(number): onShortcut?(.selectTab(number))
        case .browserNew: onShortcut?(.newTab)
        case .browserReopen: onShortcut?(.reopenClosedTab)
        case .browserClose: onShortcut?(.closeTab)
        case .browserCopy: edit(.copy)
        case .browserCut: edit(.cut)
        case .browserPaste: edit(.paste)
        case .browserSelectAll: edit(.selectAll)
        case .browserUndo: edit(.undo)
        case .browserRedo: edit(.redo)
        case .browserZoomIn: zoom(.zoomIn)
        case .browserZoomOut: zoom(.zoomOut)
        case .browserReset: zoom(.reset)
        case .browserFind: onShortcut?(.find)
        case .browserFindNext: onShortcut?(.findNext)
        case .browserFindPrevious: onShortcut?(.findPrevious)
        case .browserAddress: onShortcut?(.focusAddress)
        case .browserReload: onShortcut?(.reload)
        case .browserHardReload: onShortcut?(.reloadIgnoringCache)
        case .browserDevTools: onShortcut?(.devTools)
        case .browserPrint: onShortcut?(.print)
        case .browserBack: onShortcut?(.back)
        case .browserForward: onShortcut?(.forward)
        default: return false
        }
        return true
    }

    @objc func copy(_ sender: Any?) { edit(.copy) }
    @objc func cut(_ sender: Any?) { edit(.cut) }
    @objc func paste(_ sender: Any?) { edit(.paste) }
    @objc override func selectAll(_ sender: Any?) { edit(.selectAll) }
    @objc func undo(_ sender: Any?) { edit(.undo) }
    @objc func redo(_ sender: Any?) { edit(.redo) }
    @objc func delete(_ sender: Any?) { edit(.delete) }

    private func edit(_ action: BrowserEditAction) {
        guard let tabID else { return }
        sendCommand?(.edit(tab: tabID, action: action))
    }

    private func zoom(_ action: BrowserZoomAction) {
        guard let tabID else { return }
        sendCommand?(.zoom(tab: tabID, action: action))
    }

    func insertText(_ string: Any, replacementRange: NSRange) {
        let text = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
        markedText = ""
        markedSelection = NSRange(location: 0, length: 0)
        if isHandlingKeyDown {
            pendingInsertion = (pendingInsertion ?? "") + text
            pendingComposition = nil
            pendingUnmark = false
        } else if let tabID {
            sendCommand?(.composition(tab: tabID, composition: .commit(
                text: text, replacement: Self.range(replacementRange), relativeCursor: 0
            )))
        }
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        let attributed = (string as? NSAttributedString) ?? NSAttributedString(string: (string as? String) ?? "")
        let hadMarkedText = hasMarkedText()
        markedText = attributed.string
        markedSelection = selectedRange
        let composition: BrowserComposition
        if markedText.isEmpty {
            guard hadMarkedText else { return }
            composition = .cancel
        } else {
            composition = .set(
                text: markedText,
                underlines: Self.underlines(for: attributed, selectedRange: selectedRange),
                selection: BrowserTextRange(location: selectedRange.location, length: selectedRange.length),
                replacement: Self.range(replacementRange)
            )
        }
        if isHandlingKeyDown {
            pendingComposition = composition
        } else if let tabID {
            sendCommand?(.composition(tab: tabID, composition: composition))
        }
    }

    func unmarkText() {
        guard hasMarkedText() else { return }
        markedText = ""
        if isHandlingKeyDown {
            pendingUnmark = true
        } else if let tabID {
            sendCommand?(.composition(tab: tabID, composition: .finish(keepSelection: false)))
        }
    }

    func hasMarkedText() -> Bool { !markedText.isEmpty }

    func markedRange() -> NSRange {
        hasMarkedText() ? NSRange(location: 0, length: markedText.utf16.count) : NSRange(location: NSNotFound, length: 0)
    }

    func selectedRange() -> NSRange {
        hasMarkedText() ? markedSelection : NSRange(location: 0, length: 0)
    }

    func validAttributesForMarkedText() -> [NSAttributedString.Key] {
        [.underlineStyle, .underlineColor, .markedClauseSegment]
    }

    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        nil
    }

    func characterIndex(for point: NSPoint) -> Int { NSNotFound }

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        let rect: NSRect
        if !compositionRects.isEmpty {
            let index = range.location == NSNotFound ? 0 : min(range.location, compositionRects.count - 1)
            let bounds = compositionRects[index]
            rect = NSRect(x: bounds.x, y: bounds.y, width: bounds.width, height: bounds.height)
        } else {
            rect = NSRect(x: 0, y: 0, width: 0, height: 20)
        }
        guard let window else { return .zero }
        return window.convertToScreen(convert(viewRect(rect), to: nil))
    }

    override func doCommand(by selector: Selector) {
        if isHandlingKeyDown { passedCommand = true }
    }

    var contextMenuItems: ((BrowserContextMenu) -> BrowserPanelMenuItems)?
    private var extraMenuAction: (() -> Void)?

    func showContextMenu(_ contextMenu: BrowserContextMenu) {
        guard let tabID else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        extraMenuAction = nil
        let extras = contextMenuItems?(contextMenu) ?? BrowserPanelMenuItems()
        add(extras.leading, to: menu)
        separate(menu)
        for entry in BrowserContextMenuEntry.entries(for: contextMenu) {
            switch entry {
            case .separator: separate(menu)
            case .reload: add([BrowserPanelMenuItem(L10n.string("Reload")) { [weak self] in self?.onShortcut?(.reload) }], to: menu)
            case .page(let item): menu.addItem(pageMenuItem(item))
            }
        }
        add(extras.following, to: menu)
        separate(menu)
        add(extras.trailing, to: menu)
        separate(menu)
        add(extras.last, to: menu)
        if menu.items.last?.isSeparatorItem == true { menu.removeItem(at: menu.items.count - 1) }
        guard !menu.items.isEmpty else {
            sendCommand?(.contextMenuResult(tab: tabID, menu: contextMenu.id, commandID: nil))
            return
        }
        menuCommand = nil
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            menu.popUp(positioning: nil, at: self.viewRect(NSRect(x: contextMenu.x, y: contextMenu.y, width: 0, height: 0)).origin,
                       in: self)
            let chosen = self.menuCommand
            self.menuCommand = nil
            self.sendCommand?(.contextMenuResult(tab: tabID, menu: contextMenu.id, commandID: chosen))
            let extra = self.extraMenuAction
            self.extraMenuAction = nil
            extra?()
        }
    }

    private func separate(_ menu: NSMenu) {
        guard let last = menu.items.last, !last.isSeparatorItem else { return }
        menu.addItem(.separator())
    }

    private func pageMenuItem(_ item: BrowserContextMenuItem) -> NSMenuItem {
        let menuItem = NSMenuItem(title: item.title, action: #selector(contextMenuItemChosen(_:)), keyEquivalent: "")
        menuItem.target = self
        menuItem.tag = item.commandID ?? -1
        menuItem.isEnabled = item.isEnabled
        menuItem.state = item.isChecked ? .on : .off
        if let children = item.children {
            let submenu = NSMenu(title: item.title)
            submenu.autoenablesItems = false
            for child in children {
                if child.commandID == nil { separate(submenu) } else { submenu.addItem(pageMenuItem(child)) }
            }
            menuItem.action = nil
            menuItem.submenu = submenu
        }
        return menuItem
    }

    private func add(_ items: [BrowserPanelMenuItem], to menu: NSMenu) {
        for item in items {
            let menuItem = NSMenuItem(title: item.title, action: #selector(extraMenuItemChosen(_:)), keyEquivalent: "")
            menuItem.target = self
            menuItem.representedObject = item.action.map(BrowserPanelMenuAction.init)
            if let children = item.children {
                let submenu = NSMenu(title: item.title)
                submenu.autoenablesItems = false
                add(children, to: submenu)
                menuItem.action = nil
                menuItem.submenu = submenu
            }
            menu.addItem(menuItem)
        }
    }

    @objc private func contextMenuItemChosen(_ sender: NSMenuItem) {
        menuCommand = sender.tag
    }

    @objc private func extraMenuItemChosen(_ sender: NSMenuItem) {
        menuCommand = nil
        extraMenuAction = (sender.representedObject as? BrowserPanelMenuAction)?.perform
    }

    static func modifiers(_ flags: NSEvent.ModifierFlags) -> BrowserModifiers {
        var modifiers: BrowserModifiers = []
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.command) { modifiers.insert(.command) }
        if flags.contains(.capsLock) { modifiers.insert(.capsLock) }
        if flags.contains(.numericPad) { modifiers.insert(.keypad) }
        return modifiers
    }

    static func keyInput(_ kind: BrowserKeyInput.Kind, _ event: NSEvent) -> BrowserKeyInput {
        var modifiers = modifiers(event.modifierFlags)
        if BrowserKeyCodes.keypadKeyCodes.contains(event.keyCode) { modifiers.insert(.keypad) }
        let isKeyEvent = event.type == .keyDown || event.type == .keyUp
        if isKeyEvent, event.isARepeat { modifiers.insert(.isRepeat) }
        return BrowserKeyInput(
            kind: kind,
            windowsKeyCode: BrowserKeyCodes.windowsKeyCode(forMacKeyCode: event.keyCode),
            nativeKeyCode: Int(event.keyCode),
            character: isKeyEvent ? event.characters?.utf16.first ?? 0 : 0,
            unmodifiedCharacter: isKeyEvent ? event.charactersIgnoringModifiers?.utf16.first ?? 0 : 0,
            modifiers: modifiers,
            isSystemKey: false
        )
    }

    private static func range(_ range: NSRange) -> BrowserTextRange? {
        range.location == NSNotFound ? nil : BrowserTextRange(location: range.location, length: range.length)
    }

    static func underlines(for text: NSAttributedString, selectedRange: NSRange) -> [BrowserCompositionUnderline] {
        var underlines: [BrowserCompositionUnderline] = []
        text.enumerateAttribute(.markedClauseSegment, in: NSRange(location: 0, length: text.length)) { _, range, _ in
            let isSelected = selectedRange.length > 0 && NSIntersectionRange(range, selectedRange).length > 0
            underlines.append(BrowserCompositionUnderline(
                range: BrowserTextRange(location: range.location, length: range.length), isThick: isSelected
            ))
        }
        if underlines.isEmpty {
            underlines = [BrowserCompositionUnderline(range: BrowserTextRange(location: 0, length: text.length), isThick: false)]
        }
        return underlines
    }
}
