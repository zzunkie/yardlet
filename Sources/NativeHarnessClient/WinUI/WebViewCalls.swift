@_spi(WinRTInternal) import WebView2Core
@_spi(WinRTInternal) import WindowsFoundation

@MainActor
enum WebViewCalls {
    static func source(of core: CoreWebView2) throws -> String {
        let abi: __ABI_Microsoft_Web_WebView2_Core.ICoreWebView2 = try interface(of: core)
        return try abi.get_Source()
    }

    static func history(of core: CoreWebView2) throws -> (back: Bool, forward: Bool) {
        let abi: __ABI_Microsoft_Web_WebView2_Core.ICoreWebView2 = try interface(of: core)
        return (try abi.get_CanGoBack(), try abi.get_CanGoForward())
    }

    static func isMuted(_ core: CoreWebView2) throws -> Bool {
        let abi: __ABI_Microsoft_Web_WebView2_Core.ICoreWebView2_8 = try interface(of: core)
        return try abi.get_IsMuted()
    }

    static func setMuted(_ isMuted: Bool, _ core: CoreWebView2) throws {
        let abi: __ABI_Microsoft_Web_WebView2_Core.ICoreWebView2_8 = try interface(of: core)
        try abi.put_IsMuted(isMuted)
    }

    static func profile(of core: CoreWebView2) throws -> CoreWebView2Profile? {
        let abi: __ABI_Microsoft_Web_WebView2_Core.ICoreWebView2_13 = try interface(of: core)
        return try abi.get_Profile()
    }

    static func setDark(_ isDark: Bool, _ core: CoreWebView2) throws {
        guard let profile = try profile(of: core) else { return }
        let abi: __ABI_Microsoft_Web_WebView2_Core.ICoreWebView2Profile = try interface(of: profile)
        try abi.put_PreferredColorScheme(isDark ? .dark : .light)
    }

    static func matches(of find: CoreWebView2Find) throws -> (count: Int, active: Int) {
        let abi: __ABI_Microsoft_Web_WebView2_Core.ICoreWebView2Find = try interface(of: find)
        return (Int(try abi.get_MatchCount()), Int(try abi.get_ActiveMatchIndex()))
    }

    static func find(of core: CoreWebView2) throws -> CoreWebView2Find? {
        let abi: __ABI_Microsoft_Web_WebView2_Core.ICoreWebView2_28 = try interface(of: core)
        return try abi.get_Find()
    }

    static func answer(_ state: CoreWebView2PermissionState, _ args: CoreWebView2PermissionRequestedEventArgs) throws {
        let abi: __ABI_Microsoft_Web_WebView2_Core.ICoreWebView2PermissionRequestedEventArgs = try interface(of: args)
        try abi.put_State(state)
    }

    static func answer(_ response: CoreWebView2WebResourceResponse?,
                       _ args: CoreWebView2WebResourceRequestedEventArgs) throws {
        let abi: __ABI_Microsoft_Web_WebView2_Core.ICoreWebView2WebResourceRequestedEventArgs = try interface(of: args)
        try abi.put_Response(response)
    }

    static func open(_ window: CoreWebView2, for args: CoreWebView2NewWindowRequestedEventArgs) throws {
        let abi: __ABI_Microsoft_Web_WebView2_Core.ICoreWebView2NewWindowRequestedEventArgs = try interface(of: args)
        try abi.put_NewWindow(window)
    }

    static func setHandled(_ args: CoreWebView2NewWindowRequestedEventArgs) throws {
        let abi: __ABI_Microsoft_Web_WebView2_Core.ICoreWebView2NewWindowRequestedEventArgs = try interface(of: args)
        try abi.put_Handled(true)
    }

    private static func interface<Interface: WindowsFoundation.IInspectable>(of object: WinRTClass) throws -> Interface {
        guard let inner = object._inner else { throw XamlSetters.Released() }
        return try inner.QueryInterface()
    }
}
