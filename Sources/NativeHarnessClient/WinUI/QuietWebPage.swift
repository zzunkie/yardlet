import Foundation
@preconcurrency import WebView2Core

@MainActor
enum QuietWebPage {
    static func restrict(_ core: CoreWebView2) {
        core.downloadStarting.addHandler { _, args in args?.cancel = true }
        core.launchingExternalUriScheme.addHandler { _, args in args?.cancel = true }
        core.permissionRequested.addHandler { _, args in args?.state = .deny }
        guard let settings = core.settings else { return }
        settings.areBrowserAcceleratorKeysEnabled = false
        settings.areDefaultScriptDialogsEnabled = false
        settings.areDevToolsEnabled = false
        settings.areHostObjectsAllowed = false
        settings.isBuiltInErrorPageEnabled = false
        settings.isStatusBarEnabled = false
        settings.isZoomControlEnabled = false
    }

    static func keep(_ names: Set<String>, in menu: CoreWebView2ContextMenuRequestedEventArgs) {
        guard let items = menu.menuItems else { return }
        for index in (0..<items.size).reversed() where !names.contains(items.getAt(index)?.name ?? "") {
            items.removeAt(index)
        }
    }
}
