import Foundation
@_spi(WinRTInternal) @preconcurrency import WebView2Core

@MainActor
enum QuietWebPage {
    static func restrict(_ core: CoreWebView2) throws {
        let page: WebViewABI.ICoreWebView2 = try WebViewCalls.interface(of: core)
        let page4: WebViewABI.ICoreWebView2_4 = try WebViewCalls.interface(of: core)
        let page18: WebViewABI.ICoreWebView2_18 = try WebViewCalls.interface(of: core)
        _ = try page4.add_DownloadStarting { _, args in args?.cancel = true }
        _ = try page18.add_LaunchingExternalUriScheme { _, args in args?.cancel = true }
        _ = try page.add_PermissionRequested { _, args in args?.state = .deny }
        let settings = try WebViewCalls.restrict(core)
        try settings.put_AreDevToolsEnabled(false)
        try settings.put_IsBuiltInErrorPageEnabled(false)
    }

    static func keep(_ names: Set<String>, in menu: CoreWebView2ContextMenuRequestedEventArgs) {
        guard let items = menu.menuItems else { return }
        for index in (0..<items.size).reversed() where !names.contains(items.getAt(index)?.name ?? "") {
            items.removeAt(index)
        }
    }
}
