import AppKit
import SwiftUI

extension PrivateFeedbackContext {
    static func feedback(surface: Surface) -> Self { feedback(surface: surface, app: currentApp) }

    static func problem(surface: Surface, harness: HarnessKind?, failure: Failure, message: String? = nil) -> Self {
        problem(surface: surface, harness: harness, failure: failure, message: message, app: currentApp, macOS: currentMacOS)
    }

    static var currentApp: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = [info["CFBundleShortVersionString"] as? String,
                       (info["CFBundleVersion"] as? String).map { "(\($0))" }].compactMap { $0 }.joined(separator: " ")
        return version.isEmpty ? "development build" : version
    }

    static var currentMacOS: String {
        let system = ProcessInfo.processInfo.operatingSystemVersion
        return "macOS \(system.majorVersion).\(system.minorVersion)" + (system.patchVersion > 0 ? ".\(system.patchVersion)" : "")
    }
}

extension PrivateFeedbackClient {
    static let live = sending(
        toRelay: Bundle.main.object(forInfoDictionaryKey: RemoteControlService.builtInRelayURLKey) as? String)
}

@MainActor
enum PrivateFeedbackPresenter {
    static var open: @MainActor (_ context: PrivateFeedbackContext, _ window: NSWindow?) -> Void = present
    fileprivate(set) static var shown: PrivateFeedbackWindow?

    private static func present(_ context: PrivateFeedbackContext, over window: NSWindow?) {
        if let shown {
            shown.window.makeKeyAndOrderFront(nil)
            return
        }
        let parent = (window ?? NSApp.keyWindow ?? NSApp.mainWindow).flatMap { $0.sheetParent ?? $0 }
        let sheetParent = parent?.attachedSheet == nil ? parent : nil
        shown = PrivateFeedbackWindow(form: PrivateFeedbackForm(context: context, client: .live), over: sheetParent)
    }
}

@MainActor
final class PrivateFeedbackWindow: NSObject, NSWindowDelegate {
    let window: NSWindow
    let form: PrivateFeedbackForm

    init(form: PrivateFeedbackForm, over parent: NSWindow?) {
        self.form = form
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: PrivateFeedbackSheet.width, height: 420),
                          styleMask: parent == nil ? [.titled, .closable] : [.titled], backing: .buffered, defer: true)
        super.init()
        window.title = form.context.kind == .problem ? L10n.string("Send Problem Report") : L10n.string("Send Feedback")
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentViewController = NSHostingController(rootView: PrivateFeedbackSheet(form: form) { [weak self] in
            self?.finish()
        })
        if let parent {
            parent.beginSheet(window)
        } else {
            window.center()
            window.makeKeyAndOrderFront(nil)
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if form.mayClose() { finish() }
        return false
    }

    func finish() {
        form.cancelSending()
        if let parent = window.sheetParent { parent.endSheet(window) } else { window.orderOut(nil) }
        window.delegate = nil
        window.contentViewController = nil
        if PrivateFeedbackPresenter.shown === self { PrivateFeedbackPresenter.shown = nil }
    }
}

struct YardletSendFeedbackAction: Equatable {
    let open: @MainActor (PrivateFeedbackContext) -> Void

    @MainActor func callAsFunction(_ context: PrivateFeedbackContext) { open(context) }

    static func == (lhs: Self, rhs: Self) -> Bool { true }

    static let presenting = YardletSendFeedbackAction { PrivateFeedbackPresenter.open($0, NSApp.keyWindow) }
}

private struct YardletSendFeedbackKey: EnvironmentKey {
    static let defaultValue: YardletSendFeedbackAction? = nil
}

private struct YardletFeedbackSurfaceKey: EnvironmentKey {
    static let defaultValue = PrivateFeedbackContext.Surface.localTask
}

extension EnvironmentValues {
    var yardletSendFeedback: YardletSendFeedbackAction? {
        get { self[YardletSendFeedbackKey.self] }
        set { self[YardletSendFeedbackKey.self] = newValue }
    }

    var yardletFeedbackSurface: PrivateFeedbackContext.Surface {
        get { self[YardletFeedbackSurfaceKey.self] }
        set { self[YardletFeedbackSurfaceKey.self] = newValue }
    }
}
