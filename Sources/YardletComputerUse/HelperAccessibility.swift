import ApplicationServices
import Foundation
import YardletAgentTools

@MainActor
enum HelperAccessibility {
    struct Window {
        var element: AXUIElement
        var title: String?
        var frame: ComputerUseRect
        var isMinimized: Bool
        var isFocused: Bool
    }

    static let messagingTimeout: Float = 1.0
    static let patience: Duration = .seconds(8)
    static let mostChildren = 300
    static let deepest = 60

    static let attributes = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXIdentifierAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
        kAXPlaceholderValueAttribute, kAXEnabledAttribute, kAXFocusedAttribute,
        kAXSelectedAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute
    ] as [String]

    static let secureRoles: Set<String> = [kAXSecureTextFieldSubrole, "AXSecureTextField"]

    static let valuelessRoles: Set<String> = [
        "AXWindow", "AXGroup", "AXScrollArea", "AXSplitGroup", "AXToolbar", "AXLayoutArea", "AXLayoutItem",
        "AXList", "AXTable", "AXOutline", "AXBrowser", "AXGrid", "AXRow", "AXColumn", "AXCell", "AXTabGroup",
        "AXRadioGroup", "AXMenuBar", "AXMenu", "AXSheet", "AXDrawer", "AXSplitter", "AXImage", "AXUnknown"
    ]

    static let longLists: Set<String> = ["AXList", "AXTable", "AXOutline", "AXBrowser", "AXGrid", "AXRows"]

    static func matches(_ left: ComputerUseRect, _ right: ComputerUseRect) -> Bool {
        abs(left.x - right.x) <= 2 && abs(left.y - right.y) <= 2
            && abs(left.width - right.width) <= 2 && abs(left.height - right.height) <= 2
    }

    static func windows(of pid: Int32) -> [Window] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, messagingTimeout)
        let focused = element(app, kAXFocusedWindowAttribute)
        return elements(app, kAXWindowsAttribute).compactMap { window in
            AXUIElementSetMessagingTimeout(window, messagingTimeout)
            guard let frame = frame(of: window) else { return nil }
            return Window(element: window, title: capped(string(window, kAXTitleAttribute)), frame: frame,
                          isMinimized: bool(window, kAXMinimizedAttribute) ?? false,
                          isFocused: focused.map { CFEqual($0, window) } ?? false)
        }
    }

    static func tree(of pid: Int32, window number: UInt32, limit: Int) throws -> ComputerUseTree {
        try HelperAccess.require(.accessibility)
        let windows = try HelperApps.windows(of: pid)
        guard let listed = windows.first(where: { $0.id == number }) else {
            throw ComputerUseHelperFailure(.windowNotFound, "the window is gone")
        }
        let candidates = Self.windows(of: pid).filter { matches($0.frame, listed.frame) }
        guard let window = candidates.first(where: { $0.title == listed.title }) ?? candidates.first else {
            throw ComputerUseHelperFailure(.windowNotFound, "the window cannot be read")
        }
        let started = ContinuousClock.now
        let deadline = started + patience
        var nodes: [ComputerUseNode] = []
        var truncated = false
        var stack: [(element: AXUIElement, path: [Int])] = [(window.element, [])]
        while let (element, path) = stack.popLast() {
            guard nodes.count < limit, ContinuousClock.now < deadline else {
                truncated = true
                break
            }
            AXUIElementSetMessagingTimeout(element, messagingTimeout)
            var raw: CFArray?
            let status = AXUIElementCopyMultipleAttributeValues(element, attributes as CFArray, [], &raw)
            if status == .cannotComplete {
                if nodes.isEmpty { throw ComputerUseHelperFailure(.timedOut, "the app did not answer") }
                truncated = true
                continue
            }
            guard status == .success, let values = raw as? [AnyObject], values.count == attributes.count else {
                continue
            }
            func value(_ name: String) -> AnyObject? {
                guard let index = attributes.firstIndex(of: name) else { return nil }
                let item = values[index]
                if CFGetTypeID(item) == AXValueGetTypeID(), AXValueGetType(item as! AXValue) == .axError { return nil }
                return item
            }
            let role = value(kAXRoleAttribute) as? String ?? "AXUnknown"
            let subrole = value(kAXSubroleAttribute) as? String
            let secret = secureRoles.contains(role) || subrole.map(secureRoles.contains) == true
            let shown = secret || valuelessRoles.contains(role) ? nil : text(copy(element, kAXValueAttribute))
            var names: CFArray?
            let actions = AXUIElementCopyActionNames(element, &names) == .success ? (names as? [String] ?? []) : []
            nodes.append(ComputerUseNode(
                depth: path.count, path: path, role: role, subrole: subrole,
                identifier: capped(value(kAXIdentifierAttribute) as? String),
                title: capped(value(kAXTitleAttribute) as? String),
                label: capped(value(kAXDescriptionAttribute) as? String), value: shown,
                placeholder: capped(value(kAXPlaceholderValueAttribute) as? String), actions: actions,
                isEnabled: (value(kAXEnabledAttribute) as? Bool) ?? true,
                isFocused: (value(kAXFocusedAttribute) as? Bool) ?? false,
                isSelected: (value(kAXSelectedAttribute) as? Bool) ?? false,
                frame: rect(position: value(kAXPositionAttribute), size: value(kAXSizeAttribute))))
            guard path.count < deepest else {
                truncated = true
                continue
            }
            var children = longLists.contains(role) ? elements(element, kAXVisibleChildrenAttribute) : []
            if children.isEmpty { children = value(kAXChildrenAttribute) as? [AXUIElement] ?? [] }
            if children.count > mostChildren {
                children = Array(children.prefix(mostChildren))
                truncated = true
            }
            for (index, child) in children.enumerated().reversed() {
                stack.append((child, path + [index]))
            }
        }
        let seconds = Double((ContinuousClock.now - started).components.attoseconds) / 1e18
            + Double((ContinuousClock.now - started).components.seconds)
        return ComputerUseTree(nodes: nodes, isTruncated: truncated, seconds: seconds)
    }

    private static func capped(_ text: String?) -> String? {
        guard let text else { return nil }
        return text.count > ComputerUseWire.longestString ? String(text.prefix(ComputerUseWire.longestString)) : text
    }

    private static func copy(_ element: AXUIElement, _ name: String) -> AnyObject? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    private static func text(_ value: AnyObject?) -> String? {
        switch value {
        case let string as String: capped(string)
        case let number as NSNumber: number.stringValue
        case let url as URL: capped(url.absoluteString)
        default: nil
        }
    }

    private static func element(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success, let value,
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func elements(_ element: AXUIElement, _ name: String) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return [] }
        return value as? [AXUIElement] ?? []
    }

    private static func string(_ element: AXUIElement, _ name: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func bool(_ element: AXUIElement, _ name: String) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? Bool
    }

    private static func frame(of element: AXUIElement) -> ComputerUseRect? {
        var position: CFTypeRef?
        var size: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &position) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &size) == .success else { return nil }
        return rect(position: position, size: size)
    }

    private static func rect(position: AnyObject?, size: AnyObject?) -> ComputerUseRect? {
        guard let position, let size, CFGetTypeID(position) == AXValueGetTypeID(),
              CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        var extent = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &point),
              AXValueGetValue(size as! AXValue, .cgSize, &extent) else { return nil }
        return ComputerUseRect(x: point.x, y: point.y, width: extent.width, height: extent.height)
    }
}
