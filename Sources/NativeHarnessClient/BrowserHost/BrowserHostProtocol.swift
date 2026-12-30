import Foundation

typealias BrowserTabID = Int

struct BrowserViewport: Codable, Equatable, Sendable {
    var width: Double
    var height: Double
    var scale: Double
    var screenX: Double = 0
    var screenY: Double = 0
    var screenRectX: Double?
    var screenRectY: Double?
    var screenRectW: Double?
    var screenRectH: Double?
    var availableRectX: Double?
    var availableRectY: Double?
    var availableRectW: Double?
    var availableRectH: Double?
    var framesPerSecond: Int?

    static let offscreenDefault = BrowserViewport(width: 1280, height: 800, scale: 2)
}

struct BrowserChromiumWindowPlacement: Codable, Equatable, Sendable {
    var window: Int
    var frame: BrowserRect?
    var above: Int?
}

struct BrowserPoint: Codable, Equatable, Sendable {
    var x: Double
    var y: Double
}

struct BrowserRect: Codable, Equatable, Sendable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double
}

struct BrowserModifiers: OptionSet, Codable, Equatable, Sendable {
    let rawValue: Int

    static let capsLock = BrowserModifiers(rawValue: 1 << 0)
    static let shift = BrowserModifiers(rawValue: 1 << 1)
    static let control = BrowserModifiers(rawValue: 1 << 2)
    static let option = BrowserModifiers(rawValue: 1 << 3)
    static let leftButton = BrowserModifiers(rawValue: 1 << 4)
    static let middleButton = BrowserModifiers(rawValue: 1 << 5)
    static let rightButton = BrowserModifiers(rawValue: 1 << 6)
    static let command = BrowserModifiers(rawValue: 1 << 7)
    static let numLock = BrowserModifiers(rawValue: 1 << 8)
    static let keypad = BrowserModifiers(rawValue: 1 << 9)
    static let isLeft = BrowserModifiers(rawValue: 1 << 10)
    static let isRight = BrowserModifiers(rawValue: 1 << 11)
    static let isRepeat = BrowserModifiers(rawValue: 1 << 13)
    static let preciseScrolling = BrowserModifiers(rawValue: 1 << 14)
}

enum BrowserMouseButton: String, Codable, Equatable, Sendable {
    case left, middle, right
}

struct BrowserMouseInput: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case move, down, up, leave }
    var kind: Kind
    var x: Double
    var y: Double
    var button: BrowserMouseButton?
    var clickCount: Int = 1
    var modifiers: BrowserModifiers = []
}

struct BrowserWheelInput: Codable, Equatable, Sendable {
    var x: Double
    var y: Double
    var deltaX: Double
    var deltaY: Double
    var modifiers: BrowserModifiers = []
}

struct BrowserKeyInput: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case rawDown
        case up
        case character
    }
    var kind: Kind
    var windowsKeyCode: Int
    var nativeKeyCode: Int
    var character: UInt16 = 0
    var unmodifiedCharacter: UInt16 = 0
    var modifiers: BrowserModifiers = []
    var isSystemKey = false
}

struct BrowserTextRange: Codable, Equatable, Sendable {
    var location: Int
    var length: Int
}

struct BrowserCompositionUnderline: Codable, Equatable, Sendable {
    var range: BrowserTextRange
    var isThick: Bool
}

enum BrowserComposition: Codable, Equatable, Sendable {
    case set(text: String, underlines: [BrowserCompositionUnderline], selection: BrowserTextRange,
             replacement: BrowserTextRange?)
    case commit(text: String, replacement: BrowserTextRange?, relativeCursor: Int)
    case finish(keepSelection: Bool)
    case cancel
}

enum BrowserNavigationAction: String, Codable, Equatable, Sendable {
    case back, forward, reload, stop, reloadIgnoringCache
}

enum BrowserEditAction: String, Codable, Equatable, Sendable {
    case undo, redo, cut, copy, paste, delete, selectAll
}

enum BrowserZoomAction: String, Codable, Equatable, Sendable {
    case zoomIn, zoomOut, reset
}

struct BrowserDragInput: Codable, Equatable, Sendable {
    enum Phase: String, Codable, Sendable { case enter, over, leave, drop }
    var phase: Phase
    var x: Double
    var y: Double
    var files: [String] = []
    var operations: Int = BrowserDragOperations.copy.rawValue
    var modifiers: BrowserModifiers = []
}

struct BrowserDragOperations: OptionSet, Codable, Equatable, Sendable {
    let rawValue: Int
    static let copy = BrowserDragOperations(rawValue: 1)
    static let link = BrowserDragOperations(rawValue: 2)
    static let generic = BrowserDragOperations(rawValue: 4)
    static let move = BrowserDragOperations(rawValue: 16)
}

struct BrowserJavaScriptDialog: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case alert, confirm, prompt, beforeUnload }
    var id: Int
    var kind: Kind
    var message: String
    var defaultPrompt: String
    var origin: String
    var isReload: Bool
}

struct BrowserFileDialog: Codable, Equatable, Sendable {
    enum Mode: String, Codable, Sendable { case open, openMultiple, openFolder, save }
    var id: Int
    var mode: Mode
    var title: String
    var defaultPath: String
    var extensions: [String]
}

struct BrowserPermissionPrompt: Codable, Equatable, Sendable {
    var id: Int
    var origin: String
    var permissions: [String]
}

enum BrowserPermissionResult: String, Codable, Equatable, Sendable {
    case allow, block, dismiss
}

struct BrowserExternalAppRequest: Codable, Equatable, Sendable {
    var url: String
    var origin: String
    var userGesture: Bool
    var remembered: Bool
}

enum BrowserExternalAppOutcome: String, Codable, Equatable, Sendable {
    case opened
    case asked
    case noApp
    case ignored
}

struct BrowserDownload: Codable, Equatable, Sendable {
    enum State: String, Codable, Sendable { case started, inProgress, completed, cancelled, interrupted }
    var id: Int
    var state: State
    var fileName: String
    var path: String
    var receivedBytes: Int64
    var totalBytes: Int64
    var url: String? = nil
}

struct BrowserFindResult: Codable, Equatable, Sendable {
    var matches: Int
    var activeMatch: Int
    var isFinal: Bool
    var text: String? = nil
    var matchesCase: Bool? = nil

    func answers(_ text: String, matchCase: Bool) -> Bool {
        !text.isEmpty && self.text == text && matchesCase == matchCase
    }
}

enum BrowserFrameLayer: String, Codable, Equatable, Sendable {
    case view
    case popup
}

struct BrowserFrame: Codable, Equatable, Sendable {
    var layer: BrowserFrameLayer
    var surface: UInt64
    var pixelWidth: Int
    var pixelHeight: Int
    var sequence: UInt64
    var paintedAt: UInt64
    var source: String
}

enum BrowserCursor: String, Codable, Equatable, Sendable {
    case pointer, crosshair, hand, text, wait, progress, help, move, notAllowed, none
    case resizeEast, resizeWest, resizeNorth, resizeSouth, resizeEastWest, resizeNorthSouth
    case resizeColumn, resizeRow, grab, grabbing, zoomIn, zoomOut, contextMenu, copy, alias
}

struct BrowserContextMenuItem: Codable, Equatable, Sendable {
    var commandID: Int?
    var title: String
    var isEnabled: Bool
    var isChecked: Bool
    var children: [BrowserContextMenuItem]? = nil
}

struct BrowserContextMenu: Codable, Equatable, Sendable {
    var id: Int
    var x: Double
    var y: Double
    var items: [BrowserContextMenuItem]
    var linkURL: String? = nil
    var sourceURL: String? = nil
    var selectionText: String? = nil
    var isImage: Bool? = nil
    var isEditable: Bool? = nil
}

struct BrowserAccessibilityNode: Codable, Equatable, Sendable {
    var id: Int
    var role: String
    var name: String?
    var value: String?
    var description: String?
    var placeholder: String?
    var roleDescription: String?
    var url: String?
    var inputType: String?
    var keyShortcuts: String?
    var states: [String]?
    var checked: String?
    var selected: Bool?
    var restriction: String?
    var hasPopup: String?
    var invalid: Bool?
    var level: Int?
    var rowCount: Int?
    var columnCount: Int?
    var rowIndex: Int?
    var columnIndex: Int?
    var rowSpan: Int?
    var columnSpan: Int?
    var positionInSet: Int?
    var setSize: Int?
    var rangeValue: Double?
    var rangeMinimum: Double?
    var rangeMaximum: Double?
    var selectionStart: Int?
    var selectionEnd: Int?
    var activeDescendant: Int?
    var childTree: String?
    var children: [Int]?
    var bounds: BrowserRect?
    var container: Int?
    var scrollX: Double?
    var scrollY: Double?

    func has(_ state: String) -> Bool { states?.contains(state) ?? false }
}

struct BrowserAccessibilityTreeData: Codable, Equatable, Sendable {
    var parent: String?
    var focus: Int?
    var focusedTree: String?
    var title: String?
    var url: String?
    var loaded: Bool?
}

struct BrowserAccessibilityUpdate: Codable, Equatable, Sendable {
    var root: Int?
    var clear: Int?
    var treeData: BrowserAccessibilityTreeData?
    var nodes: [BrowserAccessibilityNode]
}

struct BrowserAccessibilityEvent: Codable, Equatable, Sendable {
    var type: String
    var id: Int?
}

struct BrowserAccessibilityTreeChange: Codable, Equatable, Sendable {
    var tree: String
    var updates: [BrowserAccessibilityUpdate]
    var events: [BrowserAccessibilityEvent]?
}

struct BrowserAccessibilityLocation: Codable, Equatable, Sendable {
    var tree: String
    var id: Int
    var container: Int?
    var bounds: BrowserRect
}

enum BrowserUnresponsiveAction: String, Codable, Equatable, Sendable {
    case wait, terminate
}

struct BrowserTabProfile: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case named, ephemeral
    }

    var key: String
    var seedFrom: String?
    var kind: Kind?
    var passkeys: Bool?
    var publicWebOnly: Bool?
}

struct BrowserImportedCookie: Codable, Equatable, Sendable {
    var name: String
    var value: String
    var domain: String
    var path: String
    var secure: Bool
    var httpOnly: Bool
    var sameSite: Int
    var priority: Int
    var expires: Int64?
}

enum BrowserHostCommand: Codable, Equatable, Sendable {
    case open(tab: BrowserTabID, url: String, viewport: BrowserViewport, profile: BrowserTabProfile? = nil)
    case importCookies(request: Int, to: BrowserTabProfile?, sites: [String], cookies: [BrowserImportedCookie])
    case openBlockedPopup(tab: BrowserTabID, popupTab: BrowserTabID)
    case popupPermission(tab: BrowserTabID, url: String, allowed: Bool)
    case resize(tab: BrowserTabID, viewport: BrowserViewport)
    case navigate(tab: BrowserTabID, url: String)
    case navigation(tab: BrowserTabID, action: BrowserNavigationAction)
    case mouse(tab: BrowserTabID, input: BrowserMouseInput)
    case wheel(tab: BrowserTabID, input: BrowserWheelInput)
    case key(tab: BrowserTabID, input: BrowserKeyInput)
    case composition(tab: BrowserTabID, composition: BrowserComposition)
    case edit(tab: BrowserTabID, action: BrowserEditAction)
    case zoom(tab: BrowserTabID, action: BrowserZoomAction)
    case audioMuted(tab: BrowserTabID, isMuted: Bool)
    case find(tab: BrowserTabID, text: String, forward: Bool, matchCase: Bool, findNext: Bool)
    case stopFinding(tab: BrowserTabID, clearSelection: Bool)
    case drag(tab: BrowserTabID, input: BrowserDragInput)
    case focus(tab: BrowserTabID, isFocused: Bool)
    case visibility(tab: BrowserTabID, isHidden: Bool)
    case contextMenuResult(tab: BrowserTabID, menu: Int, commandID: Int?)
    case print(tab: BrowserTabID)
    case copyImage(tab: BrowserTabID, url: String)
    case saveURL(tab: BrowserTabID, url: String)
    case javaScriptDialogResult(tab: BrowserTabID, dialog: Int, accepted: Bool, text: String?)
    case fileDialogResult(tab: BrowserTabID, dialog: Int, paths: [String]?)
    case cancelDownload(tab: BrowserTabID, download: Int)
    case refuseDownloads(tab: BrowserTabID, isRefused: Bool)
    case drivenByAgent(tab: BrowserTabID, isDriven: Bool)
    case permissionResult(tab: BrowserTabID, prompt: Int, result: BrowserPermissionResult)
    case accessibility(tab: BrowserTabID, isEnabled: Bool)
    case devTools(tab: BrowserTabID, message: String)
    case showDevTools(tab: BrowserTabID, inspect: BrowserPoint?, over: BrowserRect?)
    case closeDevTools(tab: BrowserTabID)
    case unresponsive(tab: BrowserTabID, action: BrowserUnresponsiveAction)
    case prepareDemotion(tab: BrowserTabID, urgent: Bool, allowAgentForm: Bool)
    case releaseBrowser(tab: BrowserTabID)
    case discard(tab: BrowserTabID, urgent: Bool)
    case close(tab: BrowserTabID)
    case requestClose(tab: BrowserTabID)
    case allowExternalApp(tab: BrowserTabID, origin: String, scheme: String)
    case guardFilledValues(tab: BrowserTabID, values: [String])
    case presentChromiumWindows(placements: [BrowserChromiumWindowPlacement])
    case closeChromiumWindows(tabs: [BrowserTabID]?)
    case shutdown
}

enum BrowserHostEvent: Codable, Equatable, Sendable {
    case ready(processID: Int, engine: String, acceleratedPaint: Bool)
    case cookiesImported(request: Int, count: Int)
    case chromiumWindow(isShown: Bool, titles: [String]?, kinds: [String]? = nil, ids: [Int]? = nil, tabs: [BrowserTabID]? = nil)
    case opened(tab: BrowserTabID)
    case frame(tab: BrowserTabID, frame: BrowserFrame)
    case popup(tab: BrowserTabID, rect: BrowserRect?)
    case cursor(tab: BrowserTabID, cursor: BrowserCursor)
    case contextMenu(tab: BrowserTabID, menu: BrowserContextMenu)
    case compositionBounds(tab: BrowserTabID, rects: [BrowserRect])
    case address(tab: BrowserTabID, url: String)
    case title(tab: BrowserTabID, title: String)
    case favicon(tab: BrowserTabID, url: String, png: Data)
    case loading(tab: BrowserTabID, isLoading: Bool, canGoBack: Bool, canGoForward: Bool)
    case loadEnd(tab: BrowserTabID, url: String, status: Int)
    case loadError(tab: BrowserTabID, url: String, code: Int, message: String)
    case console(tab: BrowserTabID, level: Int, message: String, source: String, line: Int)
    case newWindow(tab: BrowserTabID, url: String, background: Bool, userGesture: Bool)
    case blockedPopup(tab: BrowserTabID, popupTab: BrowserTabID, url: String)
    case blockedPopupRemoved(tab: BrowserTabID, popupTab: BrowserTabID)
    case blockedPopupRetry(tab: BrowserTabID, popupTab: BrowserTabID)
    case popupPermission(tab: BrowserTabID, allowed: Bool)
    case popupOpened(tab: BrowserTabID, opener: BrowserTabID, url: String, background: Bool)
    case openedTab(tab: BrowserTabID, newTab: BrowserTabID?, url: String)
    case externalApp(tab: BrowserTabID, request: BrowserExternalAppRequest)
    case externalAppHandled(tab: BrowserTabID, url: String, app: String?, outcome: BrowserExternalAppOutcome)
    case remoteDownloadStopped(tab: BrowserTabID, fileName: String)
    case newDocument(tab: BrowserTabID, url: String)
    case navigationBlocked(tab: BrowserTabID, url: String)
    case navigationRequest(tab: BrowserTabID)
    case filledValueBlocked(tab: BrowserTabID)
    case tooltip(tab: BrowserTabID, text: String?)
    case statusText(tab: BrowserTabID, text: String?)
    case zoomLevel(tab: BrowserTabID, percent: Int)
    case audible(tab: BrowserTabID)
    case javaScriptDialog(tab: BrowserTabID, dialog: BrowserJavaScriptDialog)
    case javaScriptDialogReset(tab: BrowserTabID)
    case fileDialog(tab: BrowserTabID, dialog: BrowserFileDialog)
    case dialogClosed(tab: BrowserTabID, dialog: Int)
    case permissionPrompt(tab: BrowserTabID, prompt: BrowserPermissionPrompt)
    case permissionPromptDismissed(tab: BrowserTabID, prompt: Int)
    case download(tab: BrowserTabID, download: BrowserDownload)
    case findResult(tab: BrowserTabID, result: BrowserFindResult)
    case dragOperation(tab: BrowserTabID, operations: Int)
    case passwordField(tab: BrowserTabID, isFocused: Bool)
    case editableField(tab: BrowserTabID, kind: Int, focusMoved: Bool)
    case pageCrashed(tab: BrowserTabID, reason: String, status: String? = nil, code: Int? = nil)
    case responsiveness(tab: BrowserTabID, isResponsive: Bool)
    case demotionReady(tab: BrowserTabID)
    case browserReleased(tab: BrowserTabID)
    case discarded(tab: BrowserTabID)
    case discardRefused(tab: BrowserTabID, reason: String)
    case accessibilityTree(tab: BrowserTabID, change: BrowserAccessibilityTreeChange)
    case accessibilityLocations(tab: BrowserTabID, changes: [BrowserAccessibilityLocation])
    case scrollOffset(tab: BrowserTabID, x: Double, y: Double)
    case devTools(tab: BrowserTabID, message: BrowserDevToolsMessage)
    case devToolsWindow(tab: BrowserTabID, isOpen: Bool)
    case hidden(tab: BrowserTabID)
    case closed(tab: BrowserTabID)
    case failed(message: String, tab: BrowserTabID? = nil, limit: Int? = nil)
    case terminated(reason: String)

    var tab: BrowserTabID? {
        switch self {
        case .ready, .chromiumWindow, .cookiesImported, .failed, .terminated: nil
        case .opened(let tab), .frame(let tab, _), .popup(let tab, _), .cursor(let tab, _),
             .contextMenu(let tab, _), .compositionBounds(let tab, _), .address(let tab, _),
             .title(let tab, _), .favicon(let tab, _, _), .loading(let tab, _, _, _), .loadEnd(let tab, _, _),
             .loadError(let tab, _, _, _), .console(let tab, _, _, _, _), .newWindow(let tab, _, _, _), .popupOpened(let tab, _, _, _),
             .blockedPopup(let tab, _, _), .blockedPopupRemoved(let tab, _), .blockedPopupRetry(let tab, _), .popupPermission(let tab, _),
             .openedTab(let tab, _, _), .externalApp(let tab, _), .externalAppHandled(let tab, _, _, _), .newDocument(let tab, _),
             .remoteDownloadStopped(let tab, _),
             .navigationBlocked(let tab, _), .navigationRequest(let tab), .filledValueBlocked(let tab), .tooltip(let tab, _), .statusText(let tab, _), .zoomLevel(let tab, _), .audible(let tab), .javaScriptDialog(let tab, _),
             .javaScriptDialogReset(let tab), .fileDialog(let tab, _), .dialogClosed(let tab, _), .permissionPrompt(let tab, _),
             .permissionPromptDismissed(let tab, _), .download(let tab, _),
             .findResult(let tab, _), .dragOperation(let tab, _), .passwordField(let tab, _), .editableField(let tab, _, _), .pageCrashed(let tab, _, _, _), .responsiveness(let tab, _),
             .demotionReady(let tab), .browserReleased(let tab), .discarded(let tab), .discardRefused(let tab, _),
             .accessibilityTree(let tab, _), .accessibilityLocations(let tab, _), .scrollOffset(let tab, _, _),
             .devTools(let tab, _), .devToolsWindow(let tab, _), .hidden(let tab), .closed(let tab):
            tab
        }
    }
}

enum BrowserEditableField: Int, Sendable {
    case text = 1, password, email, url, telephone, numeric, decimal, search

    var inputMode: String? {
        switch self {
        case .text: nil
        case .password: "password"
        case .email: "email"
        case .url: "url"
        case .telephone: "tel"
        case .numeric: "numeric"
        case .decimal: "decimal"
        case .search: "search"
        }
    }
}

@MainActor
protocol BrowserHostConnection: AnyObject {
    var eventHandler: ((BrowserHostEvent) -> Void)? { get set }
    func send(_ command: BrowserHostCommand)
    func terminate()
    func waitUntilExit(timeout: Duration) -> Bool
    func watch(_ tab: BrowserTabID, isWatched: Bool)
    func tookFiles(_ dialog: Int, in tab: BrowserTabID) -> Bool?
}

extension BrowserHostConnection {
    func waitUntilExit(timeout: Duration) -> Bool { false }
    func watch(_ tab: BrowserTabID, isWatched: Bool) {}
    func tookFiles(_ dialog: Int, in tab: BrowserTabID) -> Bool? { true }
}
