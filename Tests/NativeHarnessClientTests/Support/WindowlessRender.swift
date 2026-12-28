import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient

@MainActor
enum WindowlessRender {
    enum Appearance: String, CaseIterable, Sendable {
        case light
        case dark

        init(_ colorScheme: ColorScheme) {
            self = colorScheme == .dark ? .dark : .light
        }

        var colorScheme: ColorScheme { self == .dark ? .dark : .light }
        var appKitName: NSAppearance.Name { self == .dark ? .darkAqua : .aqua }
        var suffix: String { rawValue }
    }

    struct Capture {
        let bitmap: NSBitmapImageRep
        let backingScaleFactor: CGFloat
    }

    nonisolated static let repositoryRoot = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    static func directory(_ folder: String) throws -> URL {
        let directory = repositoryRoot.appending(path: ".build/\(folder)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    static func image<Content: View>(
        _ content: Content, scale: CGFloat = 2, file: StaticString = #filePath, line: UInt = #line
    ) throws -> CGImage {
        let renderer = ImageRenderer(content: content)
        renderer.scale = scale
        return try XCTUnwrap(renderer.cgImage, "ImageRenderer drew nothing", file: file, line: line)
    }

    static func bitmap<Content: View>(
        _ content: Content, scale: CGFloat = 2, file: StaticString = #filePath, line: UInt = #line
    ) throws -> NSBitmapImageRep {
        NSBitmapImageRep(cgImage: try image(content, scale: scale, file: file, line: line))
    }

    private final class KeyWindow: NSWindow {
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }
        override var canBecomeKey: Bool { true }
    }

    @MainActor
    final class Host<Content: View> {
        let hosting: NSHostingView<Content>
        let window: NSWindow

        init(_ content: Content, size: NSSize, appearance: Appearance? = nil, titled: Bool = false,
             alpha: CGFloat = 1, isKey: Bool = false) {
            _ = NSApplication.shared
            hosting = NSHostingView(rootView: content)
            window = (isKey ? KeyWindow.self : NSWindow.self).init(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: titled ? [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
                                  : [.borderless],
                              backing: .buffered, defer: false)
            window.alphaValue = alpha
            if titled {
                window.titlebarAppearsTransparent = true
                window.titleVisibility = .hidden
            }
            window.isReleasedWhenClosed = false
            if let appearance { window.appearance = NSAppearance(named: appearance.appKitName) }
            window.contentView = hosting
            if isKey {
                window.becomeKey()
                window.becomeMain()
            }
        }

        var backingScaleFactor: CGFloat { window.backingScaleFactor }

        private var areaStates: [ObjectIdentifier: (area: NSTrackingArea, isInside: Bool)] = [:]

        var isPointerCovered = false
        var windowUnderPointerQueries = 0

        func isMovable(withPointerAt point: CGPoint) throws -> Bool {
            func exclusions(in view: NSView) -> [WindowMoveExclusionView] {
                (view as? WindowMoveExclusionView).map { [$0] } ?? view.subviews.flatMap(exclusions)
            }
            let location = NSPoint(x: point.x, y: window.frame.height - point.y)
            WindowMoveExclusionView.pointerLocation = { [weak window] in $0 === window ? location : nil }
            WindowMoveExclusionView.isWindowUnderPointer = { [weak self] window in
                guard let self else { return false }
                windowUnderPointerQueries += 1
                return window === self.window && !isPointerCovered
            }
            for exclusion in exclusions(in: hosting) {
                guard let area = exclusion.trackingAreas.first else { continue }
                let tracked = area.options.contains(.inVisibleRect) ? exclusion.visibleRect : area.rect
                let isIn = exclusion.convert(tracked, to: nil).contains(location)
                let id = ObjectIdentifier(area)
                let wasIn = areaStates[id]?.isInside ?? area.options.contains(.assumeInside)
                areaStates[id] = (area, isIn)
                guard isIn != wasIn else { continue }
                let event = try XCTUnwrap(NSEvent.enterExitEvent(
                    with: isIn ? .mouseEntered : .mouseExited, location: location, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    eventNumber: 0, trackingNumber: Int(bitPattern: Unmanaged.passUnretained(area).toOpaque()),
                    userData: nil))
                let owner = try XCTUnwrap(area.owner as? NSResponder)
                if isIn { owner.mouseEntered(with: event) } else { owner.mouseExited(with: event) }
            }
            settle(passes: 1, interval: 0.01)
            return window.isMovable
        }

        func settle(passes: Int = 8, interval: TimeInterval = 0.03) {
            for _ in 0..<passes {
                hosting.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(interval))
            }
        }

        func settle(
            until isDone: () -> Bool, timeout: TimeInterval = testWaitLimitSeconds,
            file: StaticString = #filePath, line: UInt = #line
        ) async {
            let deadline = Date().addingTimeInterval(timeout)
            while true {
                settle(passes: 1)
                if isDone() { return }
                guard Date() < deadline else {
                    return XCTFail("The view did not settle in \(timeout) seconds", file: file, line: line)
                }
                await Task.yield()
                try? await Task.sleep(for: .milliseconds(10))
            }
        }

        func settle(
            until isDone: () -> Bool, timeout: TimeInterval = testWaitLimitSeconds,
            file: StaticString = #filePath, line: UInt = #line
        ) {
            let deadline = Date().addingTimeInterval(timeout)
            while true {
                settle(passes: 1, interval: 0.01)
                if isDone() { return }
                guard Date() < deadline else {
                    return XCTFail("The view did not settle in \(timeout) seconds", file: file, line: line)
                }
            }
        }

        func settle(scrollers style: NSScroller.Style) {
            settle(passes: 2)
            for scroll in WindowlessRender.scrollViews(in: hosting) { scroll.scrollerStyle = style }
            settle(passes: 10)
        }

        func capture(file: StaticString = #filePath, line: UInt = #line) throws -> Capture {
            Capture(bitmap: try WindowlessRender.capture(hosting, file: file, line: line),
                    backingScaleFactor: backingScaleFactor)
        }

        func accessibilityElements(visibleOnly: Bool = false) -> [AccessibilityElement] {
            hosting.layoutSubtreeIfNeeded()
            return WindowlessRender.accessibilityElements(in: hosting, within: visibleOnly ? window.frame : nil)
        }

        func contextMenu(forAccessibilityLabel label: String) throws -> NSMenu {
            hosting.layoutSubtreeIfNeeded()
            let frame = try WindowlessRender.withAccessibilityTree {
                try XCTUnwrap(hosting.firstElement(matchingLabel: { $0 == label })?.accessibilityFrame?(), label)
            }
            let location = window.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.midY))
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: location, modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            var target = hosting.hitTest(location)
            while let view = target {
                if let menu = view.menu(for: event) { return menu }
                target = view.superview
            }
            return try XCTUnwrap(nil, "No context menu for \(label)")
        }

        func close() {
            WindowMoveExclusionView.pointerLocation = { _ in nil }
            WindowMoveExclusionView.isWindowUnderPointer = { _ in false }
            window.contentView = nil
            window.close()
        }
    }

    static func hosted<Content: View>(
        _ content: Content, size: NSSize, appearance: Appearance? = nil, passes: Int = 8,
        file: StaticString = #filePath, line: UInt = #line
    ) throws -> Capture {
        let host = Host(content, size: size, appearance: appearance)
        defer { host.close() }
        host.settle(passes: passes)
        return try host.capture(file: file, line: line)
    }

    @discardableResult
    static func hostedInBothAppearances<Content: View>(
        _ name: String, in directory: URL, size: NSSize, passes: Int = 8,
        file: StaticString = #filePath, line: UInt = #line,
        content: (Appearance) -> Content
    ) throws -> [Capture] {
        try Appearance.allCases.map { appearance in
            let capture = try hosted(content(appearance), size: size, appearance: appearance, passes: passes,
                                     file: file, line: line)
            try writePNG(capture.bitmap, to: directory.appending(path: "\(name)-\(appearance.suffix).png"),
                         file: file, line: line)
            return capture
        }
    }

    static func capture(_ view: NSView, file: StaticString = #filePath, line: UInt = #line) throws
        -> NSBitmapImageRep {
        view.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds),
                                   "The view has no area to draw", file: file, line: line)
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return bitmap
    }

    static func pngData(_ bitmap: NSBitmapImageRep, file: StaticString = #filePath, line: UInt = #line) throws
        -> Data {
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:]), file: file, line: line)
    }

    static func writePNG(
        _ bitmap: NSBitmapImageRep, to url: URL, file: StaticString = #filePath, line: UInt = #line
    ) throws {
        try pngData(bitmap, file: file, line: line).write(to: url)
    }

    static func writePNG(_ image: CGImage, to url: URL, file: StaticString = #filePath, line: UInt = #line)
        throws {
        try writePNG(NSBitmapImageRep(cgImage: image), to: url, file: file, line: line)
    }

    static func drawsContent(
        _ bitmap: NSBitmapImageRep, step: Int, from start: Int = 0, background: (x: Int, y: Int) = (0, 0)
    ) -> Bool {
        let backgroundColor = bitmap.colorAt(x: background.x, y: background.y)
        return stride(from: start, to: bitmap.pixelsHigh, by: step).contains { y in
            stride(from: start, to: bitmap.pixelsWide, by: step).contains { bitmap.colorAt(x: $0, y: y) != backgroundColor }
        }
    }

    struct AccessibilityElement: Equatable, Sendable, CustomStringConvertible {
        let role: String
        let label: String
        let value: String

        var description: String {
            [role, label.isEmpty ? nil : "“\(label)”", value.isEmpty ? nil : "= “\(value)”"]
                .compactMap { $0 }.joined(separator: " ")
        }
    }

    private static let containerRoles: Set<NSAccessibility.Role> = [
        .group, .scrollArea, .splitGroup, .layoutArea, NSAccessibility.Role(rawValue: "AXOpaqueProviderGroup")
    ]

    static func accessibilityElements(in root: NSView, within visibleFrame: NSRect? = nil) -> [AccessibilityElement] {
        withAccessibilityTree { listedElements(in: root, within: visibleFrame) }
    }

    static func pressSegment(_ title: String, in root: NSView) -> Bool {
        withAccessibilityTree {
            func visit(_ node: AnyObject) -> AnyObject? {
                for case let child as AnyObject in (node.accessibilityChildren?() ?? nil) ?? [] {
                    if child.accessibilityRole?() == .radioButton,
                       (child.accessibilityTitle?() ?? nil) == title || (child.accessibilityLabel?() ?? nil) == title { return child }
                    if let found = visit(child) { return found }
                }
                return nil
            }
            guard let segment = visit(root) else { return false }
            _ = segment.accessibilityPerformPress?()
            return true
        }
    }

    static func scrollViews(in view: NSView) -> [NSScrollView] {
        ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap { scrollViews(in: $0) }
    }

    static func overlayScrollers() -> () -> Void {
        scrollers(.overlay)
    }

    static func scrollers(_ style: NSScroller.Style) -> () -> Void {
        let arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        let shown = style == .legacy ? "Always" : "WhenScrolling"
        UserDefaults.standard.setVolatileDomain(arguments.merging(["AppleShowScrollBars": shown]) { $1 },
                                                forName: UserDefaults.argumentDomain)
        NotificationCenter.default.post(name: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil)
        return {
            UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
            NotificationCenter.default.post(name: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil)
        }
    }

    static func withAccessibilityTree<T>(_ body: () throws -> T) rethrows -> T {
        let wasEnhanced = enhancedUserInterface
        enhancedUserInterface = true
        defer { enhancedUserInterface = wasEnhanced }
        return try body()
    }

    private static func listedElements(in root: NSView, within visibleFrame: NSRect?) -> [AccessibilityElement] {
        var elements: [AccessibilityElement] = []
        var visited: Set<ObjectIdentifier> = [ObjectIdentifier(root)]
        func visit(_ node: AnyObject, listedParent: AccessibilityElement?, clip: NSRect?) {
            for case let child as AnyObject in (node.accessibilityChildren?() ?? nil) ?? [] {
                guard visited.insert(ObjectIdentifier(child)).inserted else { continue }
                guard let role = child.accessibilityRole?() ?? nil else {
                    visit(child, listedParent: listedParent, clip: clip)
                    continue
                }
                if role == .scrollBar { continue }
                let value: Any? = (child.accessibilityValue?() as Any??) ?? nil
                let element = AccessibilityElement(
                    role: role.rawValue,
                    label: text(attribute("accessibilityLabel", of: child) ?? attribute("accessibilityTitle", of: child)),
                    value: text(value)
                )
                let frame = child.accessibilityFrame?() ?? .zero
                let isVisible = clip.map { frame.height > 0 && frame.intersects($0) } ?? true
                let isListed = (child.isAccessibilityElement?() ?? false)
                    && !(containerRoles.contains(role) && element.label.isEmpty && element.value.isEmpty)
                    && element != listedParent && isVisible
                if isListed { elements.append(element) }
                let childClip = clip.map { role == .scrollArea ? $0.intersection(frame) : $0 }
                visit(child, listedParent: isListed ? element : listedParent, clip: childClip)
            }
        }
        visit(root, listedParent: nil, clip: visibleFrame)
        return elements
    }

    private static let enhancedUserInterfaceAttribute = "AXEnhancedUserInterface" as NSString

    private static var enhancedUserInterface: Bool {
        get {
            let value = NSApplication.shared.perform(
                NSSelectorFromString("accessibilityAttributeValue:"), with: enhancedUserInterfaceAttribute
            )?.takeUnretainedValue()
            return (value as? NSNumber)?.boolValue ?? false
        }
        set {
            _ = NSApplication.shared.perform(
                NSSelectorFromString("accessibilitySetValue:forAttribute:"),
                with: NSNumber(value: newValue), with: enhancedUserInterfaceAttribute
            )
        }
    }

    nonisolated static func name(of element: AnyObject) -> String {
        let label = text(attribute("accessibilityLabel", of: element))
        return label.isEmpty ? text(attribute("accessibilityTitle", of: element)) : label
    }

    private nonisolated static func attribute(_ name: String, of element: AnyObject) -> Any? {
        let selector = NSSelectorFromString(name)
        guard let object = element as? NSObject, object.responds(to: selector) else { return nil }
        return object.perform(selector)?.takeUnretainedValue()
    }

    private nonisolated static func text(_ value: Any?) -> String {
        switch value {
        case let string as String: string
        case let attributed as NSAttributedString: attributed.string
        case let number as NSNumber: number.stringValue
        case let url as URL: url.absoluteString
        case nil: ""
        case let other?: String(describing: other)
        }
    }
}

extension NSView {
    func pressAccessibilityElement(labelled label: String) -> Bool {
        pressAccessibilityElement { $0 == label }
    }

    func pressAccessibilityElement(where matches: (String) -> Bool) -> Bool {
        WindowlessRender.withAccessibilityTree {
            firstElement(matchingLabel: matches)?.accessibilityPerformPress?() ?? false
        }
    }

    fileprivate func firstElement(matchingLabel matches: (String) -> Bool) -> AnyObject? {
        func visit(_ node: AnyObject) -> AnyObject? {
            for case let child as AnyObject in (node.accessibilityChildren?() ?? nil) ?? [] {
                if let label = child.accessibilityLabel?() ?? nil, matches(label) { return child }
                if let found = visit(child) { return found }
            }
            return nil
        }
        return visit(self)
    }
}
