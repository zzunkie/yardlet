@_spi(WinRTInternal) import WebView2Core
@_spi(WinRTInternal) import WindowsFoundation

typealias WebViewABI = __ABI_Microsoft_Web_WebView2_Core

@MainActor
enum WebViewCalls {
    static func options(profile: String, isPrivate: Bool,
                        in environment: CoreWebView2Environment) throws -> CoreWebView2ControllerOptions {
        guard let options = try environment.createCoreWebView2ControllerOptions() else { throw WebPageHostError.noPage }
        let abi: WebViewABI.ICoreWebView2ControllerOptions = try interface(of: options)
        try abi.put_ProfileName(profile)
        try abi.put_IsInPrivateModeEnabled(isPrivate)
        return options
    }

    static func restrict(_ core: CoreWebView2) throws -> WebViewABI.ICoreWebView2Settings {
        let page: WebViewABI.ICoreWebView2 = try interface(of: core)
        guard let settings = try page.get_Settings() else { throw WebPageHostError.noPage }
        let keys: WebViewABI.ICoreWebView2Settings3 = try interface(of: settings)
        try keys.put_AreBrowserAcceleratorKeysEnabled(false)
        let abi: WebViewABI.ICoreWebView2Settings = try interface(of: settings)
        try abi.put_AreDefaultScriptDialogsEnabled(false)
        try abi.put_AreHostObjectsAllowed(false)
        try abi.put_IsStatusBarEnabled(false)
        try abi.put_IsZoomControlEnabled(false)
        return abi
    }

    static func setDownloadFolder(_ folder: String, _ core: CoreWebView2) throws {
        guard let profile = try profile(of: core) else { return }
        let abi: WebViewABI.ICoreWebView2Profile = try interface(of: profile)
        try abi.put_DefaultDownloadFolderPath(folder)
    }

    static func ready(_ core: CoreWebView2, in environment: CoreWebView2Environment) throws -> (processID: Int, version: String) {
        let page: WebViewABI.ICoreWebView2 = try interface(of: core)
        let abi: WebViewABI.ICoreWebView2Environment = try interface(of: environment)
        return (Int(try page.get_BrowserProcessId()), try abi.get_BrowserVersionString())
    }

    static func source(of core: CoreWebView2) throws -> String {
        let abi: WebViewABI.ICoreWebView2 = try interface(of: core)
        return try abi.get_Source()
    }

    static func history(of core: CoreWebView2) throws -> (back: Bool, forward: Bool) {
        let abi: WebViewABI.ICoreWebView2 = try interface(of: core)
        return (try abi.get_CanGoBack(), try abi.get_CanGoForward())
    }

    static func isMuted(_ core: CoreWebView2) throws -> Bool {
        let abi: WebViewABI.ICoreWebView2_8 = try interface(of: core)
        return try abi.get_IsMuted()
    }

    static func setMuted(_ isMuted: Bool, _ core: CoreWebView2) throws {
        let abi: WebViewABI.ICoreWebView2_8 = try interface(of: core)
        try abi.put_IsMuted(isMuted)
    }

    static func profile(of core: CoreWebView2) throws -> CoreWebView2Profile? {
        let abi: WebViewABI.ICoreWebView2_13 = try interface(of: core)
        return try abi.get_Profile()
    }

    static func setDark(_ isDark: Bool, _ core: CoreWebView2) throws {
        guard let profile = try profile(of: core) else { return }
        let abi: WebViewABI.ICoreWebView2Profile = try interface(of: profile)
        try abi.put_PreferredColorScheme(isDark ? .dark : .light)
    }

    static func matches(of find: CoreWebView2Find) throws -> (count: Int, active: Int) {
        let abi: WebViewABI.ICoreWebView2Find = try interface(of: find)
        return (Int(try abi.get_MatchCount()), Int(try abi.get_ActiveMatchIndex()))
    }

    static func find(of core: CoreWebView2, onChange: @escaping @MainActor () -> Void) throws -> CoreWebView2Find? {
        let abi: WebViewABI.ICoreWebView2_28 = try interface(of: core)
        guard let find = try abi.get_Find() else { return nil }
        let events: WebViewABI.ICoreWebView2Find = try interface(of: find)
        _ = try events.add_MatchCountChanged { _, _ in onChange() }
        _ = try events.add_ActiveMatchIndexChanged { _, _ in onChange() }
        return find
    }

    static func findOptions(_ text: String, matchCase: Bool, for core: CoreWebView2) throws -> CoreWebView2FindOptions? {
        let page: WebViewABI.ICoreWebView2_2 = try interface(of: core)
        guard let options = try page.get_Environment()?.createFindOptions() else { return nil }
        let abi: WebViewABI.ICoreWebView2FindOptions = try interface(of: options)
        try abi.put_FindTerm(text)
        try abi.put_IsCaseSensitive(matchCase)
        try abi.put_ShouldHighlightAllMatches(true)
        try abi.put_SuppressDefaultFindDialog(true)
        return options
    }

    static func state(of download: CoreWebView2DownloadOperation) throws
        -> (state: CoreWebView2DownloadState, reason: CoreWebView2DownloadInterruptReason) {
        let abi: WebViewABI.ICoreWebView2DownloadOperation = try interface(of: download)
        return (try abi.get_State(), try abi.get_InterruptReason())
    }

    static func progress(of download: CoreWebView2DownloadOperation) throws
        -> (path: String, received: Int64, total: Int64, address: String) {
        let abi: WebViewABI.ICoreWebView2DownloadOperation = try interface(of: download)
        return (try abi.get_ResultFilePath(), try abi.get_BytesReceived(), try abi.get_TotalBytesToReceive(), try abi.get_Uri())
    }

    static func accept(_ args: CoreWebView2ScriptDialogOpeningEventArgs, text: String?) throws {
        let abi: WebViewABI.ICoreWebView2ScriptDialogOpeningEventArgs = try interface(of: args)
        if let text, try abi.get_Kind() == .prompt { try abi.put_ResultText(text) }
        try abi.Accept()
    }

    static func answer(_ args: CoreWebView2BasicAuthenticationRequestedEventArgs, name: String, password: String) throws {
        let abi: WebViewABI.ICoreWebView2BasicAuthenticationRequestedEventArgs = try interface(of: args)
        guard let response = try abi.get_Response() else { return try abi.put_Cancel(true) }
        let words: WebViewABI.ICoreWebView2BasicAuthenticationResponse = try interface(of: response)
        try words.put_UserName(name)
        try words.put_Password(password)
    }

    static func cancel(_ args: CoreWebView2BasicAuthenticationRequestedEventArgs) throws {
        let abi: WebViewABI.ICoreWebView2BasicAuthenticationRequestedEventArgs = try interface(of: args)
        try abi.put_Cancel(true)
    }

    static func cookies(of core: CoreWebView2) throws -> CoreWebView2CookieManager? {
        let abi: WebViewABI.ICoreWebView2_2 = try interface(of: core)
        return try abi.get_CookieManager()
    }

    static func place(of cookie: CoreWebView2Cookie) throws -> WebPageCookies.Place {
        let abi: WebViewABI.ICoreWebView2Cookie = try interface(of: cookie)
        return try .init(name: abi.get_Name(), domain: abi.get_Domain(), path: abi.get_Path())
    }

    static func fill(_ made: CoreWebView2Cookie, from cookie: BrowserImportedCookie) throws {
        let abi: WebViewABI.ICoreWebView2Cookie = try interface(of: made)
        try abi.put_IsSecure(cookie.secure)
        try abi.put_IsHttpOnly(cookie.httpOnly)
        try abi.put_SameSite(WebPageCookies.sameSite(cookie.sameSite))
        if let expires = WebPageCookies.expires(cookie) { try abi.put_Expires(expires) }
    }

    static func answer(_ state: CoreWebView2PermissionState, _ args: CoreWebView2PermissionRequestedEventArgs) throws {
        let abi: WebViewABI.ICoreWebView2PermissionRequestedEventArgs = try interface(of: args)
        try abi.put_State(state)
    }

    static func answer(_ response: CoreWebView2WebResourceResponse?,
                       _ args: CoreWebView2WebResourceRequestedEventArgs) throws {
        let abi: WebViewABI.ICoreWebView2WebResourceRequestedEventArgs = try interface(of: args)
        try abi.put_Response(response)
    }

    static func open(_ window: CoreWebView2, for args: CoreWebView2NewWindowRequestedEventArgs) throws {
        let abi: WebViewABI.ICoreWebView2NewWindowRequestedEventArgs = try interface(of: args)
        try abi.put_NewWindow(window)
    }

    static func setHandled(_ args: CoreWebView2NewWindowRequestedEventArgs) throws {
        let abi: WebViewABI.ICoreWebView2NewWindowRequestedEventArgs = try interface(of: args)
        try abi.put_Handled(true)
    }

    static func interface<Interface: WindowsFoundation.IInspectable>(of object: WinRTClass) throws -> Interface {
        guard let inner = object._inner else { throw XamlSetters.Released() }
        return try inner.QueryInterface()
    }
}
