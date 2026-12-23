# Windows browser host (WebView2)

How the Windows app runs the browser. The host is built; the panel that shows its pages is not yet, so the app has no
browser for people or agents ([PLATFORM_PORTABILITY](../PLATFORM_PORTABILITY.md), "The Windows app"). It rests on the
product decision (CEF on macOS, WebView2 on Windows). How the browser works on macOS is in
[BROWSER_HOST](../BROWSER_HOST.md); where this document describes the macOS side, that document is right.

## 1. Principles

- The browser host protocol (`Sources/NativeHarnessClient/BrowserHost/BrowserHostProtocol.swift`), its client, the
  DevTools (CDP) client, the agent browser tools and the Yardlet MCP server are the same code as on macOS. Windows adds
  one `BrowserHostConnection` that runs the protocol on WebView2.
- WebView2 is a Chromium runtime Windows shares and updates (Evergreen), so the app does not grow, and the runtime
  starts the browser, renderer and GPU processes itself. There is no host process of Yardlet's: the connection lives in
  the app, on the main thread, which WebView2 requires.
- Each tab is WinUI's own `WebView2` control, not a controller with a window handle of its own. The control is an
  element like any other, so Yardlet's bars, dialogs and popups lie over a page, and input, the Korean IME, the cursor,
  `<select>` popups, the context menu and accessibility work without forwarding.

## 2. The parts

| File (`Sources/NativeHarnessClient/WinUI`) | What it does |
|---|---|
| `AppBrowser.swift` | The app's one browser: its folder, the client, the task profiles, the address history and what sites may do |
| `WebPageHost.swift` | The connection: makes the environment, opens and closes pages, opens the windows pages ask for |
| `WebPage.swift` | One tab: turns the control's events into the protocol's and carries out its commands |
| `WebPageParking.swift` | The window that holds the pages no panel shows |
| `WebPageRules.swift` | The names, codes and rules the page uses, as plain functions |
| `WebPageSiteChoices.swift` | Which sites may open windows and other apps, by profile |
| `QABrowserCheck.swift` | Opens real pages and checks what comes back (`Windows/scripts/check-browser.ps1`) |

**Pages no panel shows** still have to run: an agent uses them, and a video goes on. A control that is in no window, or
collapsed, tells its page that it is hidden, and frames stop. So such a page sits in a second window of the app that is
off every screen, takes no focus and is in no window list. It is drawn there, DevTools captures it, and it keeps its
state when it moves to a panel and back. When the client hides a tab, the control is collapsed.

## 3. Protocol mapping

### Commands

| Protocol command | WebView2 |
|---|---|
| `open` | A control in the parking window with the one environment, its profile given with the controller's options, then `Navigate` |
| `resize` | The size of a parked control. In a panel the layout sizes it |
| `navigate`, `navigation` | `Navigate`, `GoBack`, `GoForward`, `Reload`, `Stop`; reload without the cache is DevTools' `Page.reload` |
| `focus` | `Focus(Programmatic)`, which does not bring the app's window to the front |
| `visibility` | The control's visibility while it is parked |
| `devTools` | `CallDevToolsProtocolMethodAsync`, and `…ForSessionAsync` for a frame's session. The answer goes back as the protocol's own message |
| `zoom` | DevTools' `Emulation.setDeviceMetricsOverride` with a scale, since the control does not give its zoom factor. Kept by site and profile until the app quits |
| `find`, `stopFinding` | `CoreWebView2.Find`, with its own dialog turned off |
| `javaScriptDialogResult`, `permissionResult` | The answer to the event held by its deferral |
| `requestClose` | DevTools' `Page.close`, which runs the page's `beforeunload` first; the page is closed at `WindowCloseRequested` |
| `openBlockedPopup` | A page of its own with the address that was held back |
| `popupPermission`, `allowExternalApp` | Written to `SiteChoices.json` in the browser's folder |
| `prepareDemotion`, `discard` | Refused: the memory saver is not built on Windows yet |
| `close`, `shutdown` | The control is closed. At shutdown every page and the parking window close, and the runtime ends its processes |
| `mouse`, `wheel`, `key`, `composition`, `edit`, `drag`, `contextMenuResult`, `accessibility` | Not used: the control takes the input itself |

### Events

| Protocol event | WebView2 |
|---|---|
| `ready`, `opened` | The first page's control has its browser, and each page's has |
| `loading` | `NavigationStarting`, `NavigationCompleted` and `HistoryChanged` |
| `address`, `newDocument` | `SourceChanged` and `ContentLoading`. For a new document the address waits for the content, so a page that failed is told as an error before its address, as on macOS |
| `loadEnd`, `loadError` | `NavigationCompleted`: a page with an HTTP status ends, an error page fails, with Chromium's code for the reason |
| `navigationBlocked` | `NavigationStarting` with an address outside the URL policy ([BROWSER_HOST](../BROWSER_HOST.md) section 3), cancelled |
| `externalApp` | `LaunchingExternalUriScheme`, cancelled; the client asks and opens the app. WebView2 says nothing about an address no app has: that navigation only ends, and the client is told then, so it can answer that no app opens it |
| `popupOpened`, `blockedPopup` | `NewWindowRequested`: with a click or key of the person's or for an allowed site, a new page becomes the window, keeping `window.opener`; without, it is held back |
| `javaScriptDialog` | `ScriptDialogOpening`, with the default dialogs turned off |
| `permissionPrompt` | `PermissionRequested`. Allow and Block are kept in the profile; closing the question is not |
| `download` | `DownloadStarting`, with WebView2's own list turned off, and the operation's events |
| `title`, `favicon`, `statusText`, `audible` | `DocumentTitleChanged`, `FaviconChanged`, `StatusBarTextChanged`, `IsDocumentPlayingAudioChanged` |
| `pageCrashed`, `responsiveness`, `terminated` | `ProcessFailed` for the page's process, for one that does not answer, and for the browser's |
| `devTools` | A receiver for each DevTools event the client reads |
| `frame`, `popup`, `cursor`, `contextMenu`, `compositionBounds` | Do not occur: the control draws the page |

A file chooser is WebView2's own, which is Windows' dialog.

## 4. Profiles and folders

- The environment's folder is `Browser` in Yardlet's data folder (`%LOCALAPPDATA%\Yardlet\Browser`). WebView2 keeps
  its own folder `EBWebView` there and a folder for each profile in it, and seals cookies with DPAPI.
- A task's profile ([BROWSER_SESSION_ISOLATION](../BROWSER_SESSION_ISOLATION.md)) is a WebView2 profile: the shared one
  is `Default`, a named one `Profile-<id>`, and a temporary one an InPrivate profile that ends with its last page.
- Tracking prevention is off, since the macOS browser has none and pages should behave the same on both.

## 5. The bindings and the library

- WinUI's control and all of `Microsoft.Web.WebView2.Core` are projected (`Windows/Bindings/projections.json`). WinUI's
  module imports WebView2's, so it is built first.
- `Microsoft.Web.WebView2.Core.dll` from the same package lies beside the executable (`place-bootstrapper.ps1`). An
  unpackaged app has no registration for its classes, so the bindings look for a class in a library named after its
  namespace, as C++/WinRT and C#/WinRT do. That is a patch on the generator
  (`Windows/Bindings/swift-winrt-patches/0003-find-components-beside-the-app.patch`).

## 6. Distribution

- Windows 11 and current Windows 10 have the Evergreen WebView2 Runtime. Without it Yardlet has no browser
  (`AppBrowser.isAvailable`). A runtime older than the package the bindings come from counts as none, since a call it
  does not know would end the app (`WebPageRules.oldestRuntimeBuild`). Bundling a fixed version in the app is not used,
  because of its size.

## 7. Not built yet

- The panel, with its tabs, address field, bars, shortcuts and error pages.
- The agent's browser tools, with a file chooser the agent's click opened, and the memory saver.
- Removing the folder of a named profile that was deleted, and turning passkeys off for one.
