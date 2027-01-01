import AppKit
import SwiftUI

@MainActor
final class SettingsWindowPresenter: NSObject, NSWindowDelegate {
    enum Place: Hashable {
        case local
        case remote(String)

        var autosaveName: String {
            switch self {
            case .local: "YardletSettingsWindow"
            case .remote: "YardletRemoteSettingsWindow"
            }
        }
    }

    static let size = CGSize(width: DesignSettingsMetrics.width, height: DesignSettingsMetrics.height)
    static let minimumSize = CGSize(width: DesignSettingsMetrics.minimumWidth, height: DesignSettingsMetrics.minimumHeight)

    private static var shown: [Place: SettingsWindowPresenter] = [:]

    let place: Place
    let window: NSWindow
    let route: SettingsWindowRoute
    private weak var owner: AnyObject?
    private let onClose: (() -> Void)?

    static func isShown(_ place: Place) -> Bool { shown[place] != nil }

    static func route(_ place: Place) -> SettingsWindowRoute? { shown[place]?.route }

    static func show<Content: View>(
        _ place: Place,
        owner: AnyObject? = nil,
        request: SettingsWindowRequest?,
        hostName: String? = nil,
        usesVisualFixture: Bool = false,
        onClose: (() -> Void)? = nil,
        @ViewBuilder content: (SettingsWindowRoute) -> Content
    ) {
        if let presenter = shown[place], presenter.owner === owner {
            if let request { presenter.route.open(request) }
            presenter.bringForward()
            return
        }
        shown[place]?.window.close()
        let route = SettingsWindowRoute(hostName: hostName)
        let presenter = SettingsWindowPresenter(place: place, owner: owner, route: route, onClose: onClose,
                                                content: AnyView(YardletWindowPreferences(
                                                    usesVisualFixture: usesVisualFixture) { content(route) }))
        shown[place] = presenter
        presenter.bringForward()
    }

    static func close(_ place: Place) {
        shown[place]?.window.close()
    }

    static func close(_ place: Place, owner: AnyObject) {
        guard let presenter = shown[place], presenter.owner === owner else { return }
        presenter.window.close()
    }

    static func window(_ place: Place) -> NSWindow? { shown[place]?.window }

    private func bringForward() {
        if window.isMiniaturized { window.deminiaturize(nil) }
        if QABackground.isOn { QABackground.moveOffScreen(window) }
        window.makeKeyAndOrderFront(nil)
    }

    private init(place: Place, owner: AnyObject?, route: SettingsWindowRoute, onClose: (() -> Void)?, content: AnyView) {
        self.place = place
        self.owner = owner
        self.route = route
        self.onClose = onClose
        window = NSWindow(contentRect: NSRect(origin: .zero, size: Self.size),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: true)
        super.init()
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.toolbar = NSToolbar()
        window.toolbarStyle = .unified
        window.collectionBehavior.insert(.fullScreenNone)
        window.contentMinSize = Self.minimumSize
        window.tabbingMode = .disallowed
        window.delegate = self
        route.onTitle = { [weak window] title in window?.title = title }
        route.onClose = { [weak window] in window?.performClose(nil) }
        window.contentViewController = NSHostingController(rootView: content)
        window.setContentSize(Self.size)
        if !window.setFrameUsingName(place.autosaveName) { window.center() }
        window.setFrameAutosaveName(place.autosaveName)
        window.title = route.title
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard route.isBusy else { return true }
        NSSound.beep()
        return false
    }

    func windowWillClose(_ notification: Notification) {
        window.saveFrame(usingName: place.autosaveName)
        window.setFrameAutosaveName("")
        window.delegate = nil
        route.onTitle = nil
        route.onClose = nil
        if Self.shown[place] === self { Self.shown[place] = nil }
        onClose?()
        DispatchQueue.main.async { [window] in window.contentViewController = nil }
    }
}
