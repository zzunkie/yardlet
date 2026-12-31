import Foundation

extension RemoteProtocol {
    public static let maxTabFrameSide = 2_560
    public static let defaultTabFrameWidth = 1_280
    public static let defaultTabFrameHeight = 1_600
    public static let maxTabFrameBytes = 4 * 1024 * 1024
    public static let maxTabInputCharacters = 4_000
    public static let maxTabInputBytes = 16_000
    public static let maxTabKeyBytes = 64
    public static let tabViewportWidths = 200...1_920
    public static let tabViewportHeights = 200...2_560
    public static let tabFrameAckTimeout: TimeInterval = 10
    public static let maxTabFramesInFlight = 2
    public static let maxPendingTabInputs = 32
    public static let maxTabCopyBytes = 1_048_576
    public static let tabCopyWindow: TimeInterval = 5
    public static let printWait = "print"
}

public struct RemoteTabViewport: Codable, Hashable, Sendable {
    public var width: Int
    public var height: Int
    public var mobile: Bool?

    public init(width: Int, height: Int, mobile: Bool? = nil) {
        self.width = width
        self.height = height
        self.mobile = mobile
    }

    public var isAllowed: Bool {
        RemoteProtocol.tabViewportWidths.contains(width) && RemoteProtocol.tabViewportHeights.contains(height)
    }

    public static func fitted(width: Double, height: Double, scale: Double, mobile: Bool? = nil)
        -> (viewport: RemoteTabViewport, maxWidth: Int, maxHeight: Int)? {
        guard width.isFinite, height.isFinite, scale.isFinite, width >= 1, height >= 1, scale > 0 else { return nil }
        func within(_ value: Double, _ range: ClosedRange<Int>) -> Int {
            Int(min(max(value.rounded(), Double(range.lowerBound)), Double(range.upperBound)))
        }
        let viewportWidth = within(width, RemoteProtocol.tabViewportWidths)
        let viewportHeight = within(height, RemoteProtocol.tabViewportHeights)
        let viewport = RemoteTabViewport(width: viewportWidth, height: viewportHeight, mobile: mobile ?? (viewportWidth < 768))
        return (viewport, within(width * scale, 1...RemoteProtocol.maxTabFrameSide),
                within(height * scale, 1...RemoteProtocol.maxTabFrameSide))
    }
}

public enum RemoteTabViewportMode: String, CaseIterable, Sendable {
    case auto
    case mobile
    case desktop

    public static let mobileWidth = 390
    public static let desktopWidth = 1_280

    public func sized(width: Double, height: Double, scale: Double, autoMobile: Bool?)
        -> (viewport: RemoteTabViewport, maxWidth: Int, maxHeight: Int)? {
        guard width.isFinite, height.isFinite, scale.isFinite, width >= 1, height >= 1, scale > 0 else { return nil }
        let target: (width: Int, mobile: Bool)
        switch self {
        case .auto: return RemoteTabViewport.fitted(width: width, height: height, scale: scale, mobile: autoMobile)
        case .mobile: target = (Self.mobileWidth, true)
        case .desktop: target = (Self.desktopWidth, false)
        }
        let fit = min(1, width / Double(target.width))
        return RemoteTabViewport.fitted(width: Double(target.width), height: height / fit, scale: scale * fit,
                                        mobile: target.mobile)
    }
}

public struct RemoteTabViewportNote: Equatable, Sendable {
    public var width: Int
    public var height: Int
    public var mobile: Bool

    public init(_ viewport: RemoteTabViewport) {
        width = viewport.width
        height = viewport.height
        mobile = viewport.mobile ?? (viewport.width < 768)
    }

    public func isShown(viewportWidth: Double, viewportHeight: Double) -> Bool {
        abs(viewportWidth - Double(width)) <= 2 && abs(viewportHeight - Double(height)) <= 2
    }
}

public final class RemoteTabPermit: @unchecked Sendable {
    private let lock = NSLock()
    private var valid = true
    public let id = UUID()

    public init() {}

    public var isValid: Bool { lock.withLock { valid } }

    public func revoke() {
        lock.withLock { valid = false }
    }
}

public struct RemoteBrowserTab: Codable, Equatable, Sendable {
    public var tabId: String
    public var title: String?
    public var url: String?
    public var active: Bool?
    public var loading: Bool?
    public var canGoBack: Bool?
    public var canGoForward: Bool?
    public var waiting: String?
    public var requestId: String?
    public var reason: String?
    public var passwordField: Bool?
    public var editableField: Bool?
    public var inputMode: String?
    public var editableFocusCount: Int?
    public var permission: RemoteTabPermission?
    public var agentDriving: Bool?
    public var agentHolding: Bool?

    public init(tabId: String, title: String? = nil, url: String? = nil, active: Bool? = nil, loading: Bool? = nil,
                canGoBack: Bool? = nil, canGoForward: Bool? = nil, waiting: String? = nil, requestId: String? = nil,
                reason: String? = nil, passwordField: Bool? = nil, editableField: Bool? = nil, inputMode: String? = nil,
                editableFocusCount: Int? = nil, permission: RemoteTabPermission? = nil, agentDriving: Bool? = nil,
                agentHolding: Bool? = nil) {
        self.tabId = tabId
        self.title = title
        self.url = url
        self.active = active
        self.loading = loading
        self.canGoBack = canGoBack
        self.canGoForward = canGoForward
        self.waiting = waiting
        self.requestId = requestId
        self.reason = reason
        self.passwordField = passwordField
        self.editableField = editableField
        self.inputMode = inputMode
        self.editableFocusCount = editableFocusCount
        self.permission = permission
        self.agentDriving = agentDriving
        self.agentHolding = agentHolding
    }
}

public struct RemoteTabKeyboard: Equatable, Sendable {
    public var tabId: String
    public var editable: Bool
    public var focusCount: Int

    public init(_ tab: RemoteBrowserTab) {
        tabId = tab.tabId
        editable = tab.editableField == true
        focusCount = tab.editableFocusCount ?? 0
    }

    public enum Change: Equatable, Sendable {
        case raise
        case dismiss
    }

    public static func change(from old: RemoteTabKeyboard?, to new: RemoteTabKeyboard?) -> Change? {
        let sameTab = old != nil && old?.tabId == new?.tabId
        if let new, new.editable {
            let wasEditable = sameTab && old?.editable == true
            return !wasEditable || new.focusCount > (old?.focusCount ?? 0) ? .raise : nil
        }
        return old?.editable == true ? .dismiss : nil
    }
}

public struct RemoteTabPermission: Codable, Equatable, Sendable {
    public var prompt: Int
    public var origin: String
    public var permissions: [String]

    public init(prompt: Int, origin: String, permissions: [String]) {
        self.prompt = prompt
        self.origin = origin
        self.permissions = permissions
    }
}

public enum RemoteTabPermissionAnswer: String, Codable, Sendable, CaseIterable {
    case allow, block, dismiss
}

public struct RemoteTabFrame: Equatable, Sendable {
    public var image: Data
    public var mediaType: String
    public var width: Int
    public var height: Int
    public var viewportWidth: Double
    public var viewportHeight: Double
    public var isCoarse: Bool

    public init(image: Data, mediaType: String = "image/jpeg", width: Int, height: Int, viewportWidth: Double,
                viewportHeight: Double, isCoarse: Bool = false) {
        self.image = image
        self.mediaType = mediaType
        self.width = width
        self.height = height
        self.viewportWidth = viewportWidth
        self.viewportHeight = viewportHeight
        self.isCoarse = isCoarse
    }
}

public struct RemoteTabCopyPermit: Sendable {
    public static let wait: Duration = .seconds(RemoteProtocol.tabCopyWindow * 2)

    private var last: (taskID: String, tabID: String, at: ContinuousClock.Instant)?

    public init() {}

    public static func mayCopy(_ input: RemoteTabInput) -> Bool {
        switch input.kind {
        case .click, .text, .key: true
        case .mouse: input.action != "move"
        case .scroll, .navigate: false
        }
    }

    public mutating func note(_ input: RemoteTabInput, taskID: String, tabID: String, at now: ContinuousClock.Instant = .now) {
        if Self.mayCopy(input) { last = (taskID, tabID, now) }
    }

    public func wasLastHere(taskID: String, tabID: String, at now: ContinuousClock.Instant = .now) -> Bool {
        guard let last else { return false }
        return last.taskID == taskID && last.tabID == tabID && now - last.at <= Self.wait
    }

    public func text(of event: RemoteEvent, at now: ContinuousClock.Instant = .now) -> String? {
        guard let last, last.taskID == event.taskId, last.tabID == event.tabId, now - last.at <= Self.wait,
              let text = event.text, !text.isEmpty else { return nil }
        return text
    }
}

public struct RemoteTabInput: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case click
        case mouse
        case scroll
        case text
        case key
        case navigate
    }

    public var kind: Kind
    public var x: Double?
    public var y: Double?
    public var button: String?
    public var clickCount: Int?
    public var action: String?
    public var deltaX: Double?
    public var deltaY: Double?
    public var text: String?
    public var key: String?
    public var modifiers: [String]?

    public init(kind: Kind, x: Double? = nil, y: Double? = nil, button: String? = nil, clickCount: Int? = nil,
                action: String? = nil, deltaX: Double? = nil, deltaY: Double? = nil, text: String? = nil, key: String? = nil,
                modifiers: [String]? = nil) {
        self.kind = kind
        self.x = x
        self.y = y
        self.button = button
        self.clickCount = clickCount
        self.action = action
        self.deltaX = deltaX
        self.deltaY = deltaY
        self.text = text
        self.key = key
        self.modifiers = modifiers
    }

    public static func click(x: Double, y: Double, button: String? = nil, clickCount: Int? = nil,
                             modifiers: [String]? = nil) -> RemoteTabInput {
        RemoteTabInput(kind: .click, x: x, y: y, button: button, clickCount: clickCount, modifiers: modifiers)
    }

    public static func text(_ text: String) -> RemoteTabInput {
        RemoteTabInput(kind: .text, text: text)
    }

    public static func key(_ key: String) -> RemoteTabInput {
        RemoteTabInput(kind: .key, key: key)
    }

    public static let buttons: Set<String> = ["left", "middle", "right"]
    public static let mouseActions: Set<String> = ["down", "move", "up"]
    public static let navigateActions: Set<String> = ["back", "forward", "reload"]
    public static let modifierNames: Set<String> = ["shift", "control", "alt", "meta"]

    private static let fields: [Kind: Set<String>] = [
        .click: ["x", "y", "button", "clickCount", "modifiers"],
        .mouse: ["x", "y", "button", "clickCount", "action", "modifiers"],
        .scroll: ["x", "y", "deltaX", "deltaY", "modifiers"],
        .text: ["text"],
        .key: ["key"],
        .navigate: ["action"]
    ]

    private var present: [String] {
        [("x", x != nil), ("y", y != nil), ("button", button != nil), ("clickCount", clickCount != nil),
         ("action", action != nil), ("deltaX", deltaX != nil), ("deltaY", deltaY != nil), ("text", text != nil),
         ("key", key != nil), ("modifiers", modifiers != nil)].filter(\.1).map(\.0)
    }

    public var problem: RemoteError? {
        func bad(_ message: String) -> RemoteError { RemoteError(.badRequest, message) }
        if let stray = present.first(where: { !(Self.fields[kind] ?? []).contains($0) }) {
            return bad("\(stray) does not go with \(kind.rawValue)")
        }
        func point() -> RemoteError? {
            guard let x, let y, x.isFinite, y.isFinite, (-1...100_000).contains(x), (-1...100_000).contains(y) else {
                return bad("\(kind.rawValue) needs x and y inside the page")
            }
            return nil
        }
        if let button, !Self.buttons.contains(button) { return bad("button must be left, middle or right") }
        if let modifiers, modifiers.count > 4 || !modifiers.allSatisfy(Self.modifierNames.contains) {
            return bad("modifiers are shift, control, alt and meta")
        }
        switch kind {
        case .click:
            if let clickCount, !(1...3).contains(clickCount) { return bad("clickCount is 1, 2 or 3") }
            return point()
        case .mouse:
            guard let action, Self.mouseActions.contains(action) else { return bad("mouse needs action down, move or up") }
            return point()
        case .scroll:
            let deltas = [deltaX ?? 0, deltaY ?? 0]
            guard deltas.allSatisfy({ $0.isFinite && abs($0) <= 100_000 }), deltas.contains(where: { $0 != 0 }) else {
                return bad("scroll needs deltaX or deltaY")
            }
            return point()
        case .text:
            guard let text, !text.isEmpty else { return bad("text needs text") }
            return text.count > RemoteProtocol.maxTabInputCharacters || text.utf8.count > RemoteProtocol.maxTabInputBytes
                ? RemoteError(.tooLarge) : nil
        case .key:
            guard let key, !key.isEmpty, key.utf8.count <= RemoteProtocol.maxTabKeyBytes else {
                return bad("key needs a key name of at most \(RemoteProtocol.maxTabKeyBytes) bytes")
            }
            return nil
        case .navigate:
            guard let action, Self.navigateActions.contains(action) else {
                return bad("navigate needs action back, forward or reload")
            }
            return nil
        }
    }
}

public struct RemoteTabWatch: Hashable, Sendable {
    public var taskID: String
    public var tabID: String?
    public var viewport: RemoteTabViewport?

    public init(taskID: String, tabID: String?, viewport: RemoteTabViewport? = nil) {
        self.taskID = taskID
        self.tabID = tabID
        self.viewport = viewport
    }
}
