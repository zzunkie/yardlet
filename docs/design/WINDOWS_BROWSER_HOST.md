# Windows browser host (WebView2)

How the Windows app runs the browser, for people and for agents ([PLATFORM_PORTABILITY](../PLATFORM_PORTABILITY.md),
"The Windows app"; [AGENT_BROWSER_TOOLS](../AGENT_BROWSER_TOOLS.md)). It rests on the product decision (CEF on macOS, WebView2 on Windows). How the browser works on macOS is in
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
| `WebPageMemory.swift` | What keeps a page from being let go by the memory saver |
| `WebPageCookies.swift`, `BrowserLoginImportDialog.swift` | Taking in another browser's sign-ins, and the window that asks which |
| `WebPageWheel.swift` | Ctrl+wheel: the page first, then the zoom |
| `WebPageMenu.swift`, `BrowserPageOffers.swift` | Yardlet's entries in a page's context menu: open in a new tab, search the web, import sign-ins |
| `WebPageRules.swift` | The names, codes and rules the page uses, as plain functions |
| `WebPageSiteChoices.swift` | What each site may do, by profile: open windows and other apps, and use the location, camera and the like |
| `BrowserPanel.swift` | The panel beside a conversation: shows the tab the task's workspace names, and turns its events into the bars, covers and rows around the page |
| `SidePanelStrip.swift`, `BrowserPanelHead.swift`, `BrowserAddressField.swift`, `BrowserStartPageView.swift`, `BrowserPanelParts.swift` | The pages' tabs among the side panel's, the panel's row of buttons, address field with its suggestions, start page, and its bars, dialog, find and download rows |
| `BrowserPanelCommand.swift`, `WebPageKeys.swift` | Which keys are the browser's, and how they are taken before the page |
| `BrowserProfileParts.swift` | The profile menu, its button in the panel and the profiles in Settings |
| `BrowserAgentParts.swift` | What the panel shows while an agent works in a page: the cover with "Take control", and the agent's pointer |
| `QABrowserCheck.swift`, `QABrowserAgentCheck.swift`, `QABrowserMemoryCheck.swift`, `QABrowserWheelCheck.swift`, `QABrowserCookieCheck.swift` | Open real pages, use them as a person and as an agent would, and check what comes back (`Windows/scripts/check-browser.ps1`) |

**Pages no panel shows** still have to run: an agent uses them, and a video goes on. A control that is in no window, or
collapsed, tells its page that it is hidden, and frames stop. So such a page sits in a second window of the app that is
off every screen, takes no focus and is in no window list. It is drawn there, DevTools captures it, and it keeps its
state when it moves to a panel and back. When the client hides a tab, the control is collapsed.

**The panel** is a mode of the task's side panel (`TaskSidePanel.swift`). Which tabs a task has and which one shows is the
workspace's (`TaskWorkspaceState`), as on macOS, so the panel only follows it, and the words it shows are the Mac's too
(`Presentation/BrowserPanelText.swift`). A dialog of the page, the start page and an error lie over the page, which is made
transparent under them.

**Keys.** WebView2's window takes the keyboard while a page has it, and WinUI hears none of those keys. It is a window
of the app's own thread, though, so the message loop (`XamlApplication.keyDown`) sees each key first: the browser's
shortcuts are carried out, then the window's, and the rest goes to the page.

**The keyboard when a page fails.** At every `ProcessFailed`, also every few seconds for a page that does not answer, WinUI's
control moves the keyboard to the next control of its window, even when it was in the message box and not in the page.
`FailedPageKeyboard` hears that move, tells it from a Tab press and from a move without a failure, and gives the keyboard
back to where it was, also to another window when the page has one of its own. Only a page that is gone doesn't get it
back. The move can't be cancelled instead: WinUI makes the same one for a control that is just being taken away. A parked
page is no tab stop, so in its window there is nothing to move to.

**Picking an element.** The toolbar's button turns on DevTools' own picker (`BrowserElementPicker`, as on the Mac), and the
element clicked goes to the task's draft with a picture of it. Esc ends it; the panel takes that key before the page. A click
on the picture in the message box opens it, and "Mark Up" there, or in its menu, draws on a copy that takes its place.

**Screenshots of a page that is on screen.** For a picture of a part of the page, or at another scale, Chromium changes the
size of the live page until the picture is taken: on a display at 150 % each screenshot of the agent showed the page at
two thirds of its size for about four frames. A picture of the whole view changes nothing. So for a page a panel shows,
`WebPage` asks for the whole view when all that is wanted is in it, and cuts and reduces the picture itself
(`WinUI/WebPageShot.swift`). On a zoomed page, and at a screen size without a phone's pixel ratio, even a picture of the whole
view makes Chromium lay the page out at another scale; there the cut is made from WebView2's own preview (`CapturePreviewAsync`),
unless that would have to be enlarged. A picture asked without a part, as for a paired device, is cut there too. The preview
promises no new frame, so the page must first draw three, within 150 ms; and while a secret is hidden on the page for the picture,
the preview isn't used at all. Otherwise the picture is Chromium's own.

A part that isn't in view, a full-page screenshot, a phone's screen size and a page that scrolled meanwhile are left to Chromium.
While it works, a still of the view lies over the page (`WinUI/WebPageCover.swift`), from before the agent holds the page's layout
for a full-page screenshot until the page has drawn two frames at its own size. The still takes no clicks and no keys, goes after
one second at the latest, and goes at once when the panel changes its size or lets the page go. If it isn't there within 150 ms,
the picture is taken without it. A page nobody sees gets none.

**A page's context menu** is WebView2's. Yardlet adds what the Mac's has and WebView2's lacks, and its own "Open Link in New Tab",
which opens behind the page, replaces the one for a new window.

**A window of its own.** The panel's menu moves a task's browser into a window (`BrowserWindow`), and the panel shows where it
went. Only one of the two shows the task's tabs: `TaskWorkspaceState.isBrowserPoppedOut` says which. Closing the window, or its
last tab, brings the browser back to the panel. Keys pressed in that window stay in it.

**While an agent works in a page**, a cover lies over it, and the message loop takes the keys meant for the page, except
Ctrl+C. A click on the cover or a key names the way to take the page back. A file chooser an agent's click opened waits in a bar:
the agent answers it, or the person chooses.

**Zoom.** A page is laid out at the size of the panel, not at the interface's zoom: the panel undoes that zoom around
the page. The zoom keys and Ctrl+wheel set the site's own zoom through DevTools, since WinUI's control has no zoom. Ctrl+wheel
goes to the page first, as in a browser: a listener in every document keeps the last turns, Yardlet asks the page and its frames
what became of them (`WebPageWheel`), and zooms by the notches no page cancelled. A page that says nothing for a third of a second,
such as one with an error, is zoomed too. A PDF's viewer zooms by itself.

**Viewport.** A page given a size of its own, by the person in the panel's menu or by an agent, is laid out at that size:
the control takes the size, and the panel shrinks it to fit and centers it (`WebPageStage`). DevTools gives the page the size,
touch and a phone's name as on the Mac. The site's zoom waits until the page fills the panel again, since both use the same
DevTools setting.

**Memory saver.** Which tabs to let go, and when, is the client's choice, as on the Mac. A page stays, for the same reasons,
while it loads, uses the camera, the microphone or the screen, has played sound (unless it is muted), answers a sent form
itself (not after a redirect), is a PDF, or may send notifications (unless the PC is out of memory). WebView2 tells no page's state as a whole, so Yardlet asks the
page whether something plays or a field was filled in. The page also looks into the frames it may read, and counts those it
may not, which are asked themselves (`CoreWebView2Frame`). A page stays if it does not answer within three seconds, or if
fewer frames answered than it counted. It also stays once its developer tools were
opened from Yardlet's menu or by its key, since WebView2 does not say when they close. It tells nothing either about its
own "Inspect" in the page's menu, so a page inspected that way may be let go. Only the page's own
frames are asked: WebView2 ends the app when a frame is let go that anything had listened to for the frames inside it
(`frameCreated`), even after that listener was removed. So a page with another site's frame inside another site's frame
stays. When the last page is closed, the runtime ends its browser process too.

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
| `importCookies` | The profile's `CoreWebView2CookieManager`, from a page of that profile or one opened for it off screen, which stays 40 seconds so that Chromium has written the cookies to disk. The chosen sites' cookies are deleted, the others set, and what is there then is counted |
| `drivenByAgent` | DevTools' `Page.setInterceptFileChooserDialog`, so that a chooser an agent opens is told instead of shown; a kept Allow asks again |
| `fileDialogResult` | DevTools' `DOM.setFileInputFiles` on the field the chooser is for |
| `prepareDemotion`, `releaseBrowser` | The memory saver ([BROWSER_HOST](../BROWSER_HOST.md) section 3): the page says whether it can go, then its control is closed |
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
| `permissionPrompt` | `PermissionRequested`. Allow and Block are kept in `SiteChoices.json`, not in WebView2's profile, so a tab an agent drives can ask again; an Allow given there is not kept. WebView2 asks for each thing by itself; camera and microphone of one site within half a second are one question, as on the Mac. "Reset This Site's Permissions" in the panel's menu, there while an answer is kept for the shown site, forgets its answers, so that the site asks again |
| `chromiumWindow` | `BasicAuthenticationRequested`, for a server's or proxy's sign-in: the panel asks in a card of its own (`BrowserSignInCard`), and a tab nobody sees waits for the person. WebView2 first ends the navigation on an empty page of its own, so a failed load with a question open is told as `loadEnd` with 401 and leaves the question open. `closeChromiumWindows` cancels it. A print preview is told too (`WebPagePrints`), while an agent drives a tab or another device watches one: WebView2 has no event for it, but the preview is a DevTools target of its own (`edge://print/`), which `Target.setDiscoverTargets` announces. It is first an `other` target without an address, so a filter must let that kind through. The target does not say which page prints. A page inside `window.print()` runs no event listeners, though it still answers a script, so each page and its frames are asked whether a listener of the question's own runs, and the page that hears nothing prints; a page Yardlet itself told to print is known without asking. Pages of one renderer stand still together (a page and the window of the same site it opened), so among several the preview's own title decides, which becomes the title of the printed page 0.3 to 0.5 seconds after the preview opens; among pages of one title it is the page used last. If neither tells, the window is told without a tab. `closeChromiumWindows` attaches to the preview and sends its page's own `dialogClose`, then Escape, until the target is gone; Escape alone does nothing while the preview lacks the keyboard. Nothing is told of WebView2's own passkey and client certificate windows |
| `fileDialog` | DevTools' `Page.fileChooserOpened`, in a tab an agent drives. The field's `accept`, `multiple` and `webkitdirectory` say what it takes |
| `download` | `DownloadStarting`, with WebView2's own list turned off, and the operation's events |
| `title`, `favicon`, `statusText`, `audible` | `DocumentTitleChanged`, `FaviconChanged`, `StatusBarTextChanged`, `IsDocumentPlayingAudioChanged` |
| `pageCrashed`, `responsiveness`, `terminated` | `ProcessFailed` for the page's process, for one that does not answer, and for the browser's |
| `devTools` | A receiver for each DevTools event the client reads |
| `frame`, `popup`, `cursor`, `contextMenu`, `compositionBounds` | Do not occur: the control draws the page |

A site whose certificate Windows doesn't trust shows the failure card with "Proceed to … (unsafe)", as Chromium's own page
does on the Mac; WebView2 shows none here, since its error pages are off. Only a person can press it. It holds for that
host, that very certificate and that profile until Yardlet quits (`WebPageCertificate`; WebView2 itself keeps it for the host
and the certificate, so for its other ports too); another certificate asks again, and a revoked one can't be let through. A site that asks for
trusted connections only (HSTS) stays closed also after the press, and WebView2 tells that only then: the card comes again,
without the button and with the reason.

WinUI's control multiplies its scale by Windows' text size, so a page is that much smaller in its own pixels than the
control. A `BrowserViewport` is in the page's own pixels, so `BrowserPanel`, `WebPage` and `WebPageStage` divide by
`TextScale` where they measure a control, and multiply where they give one its size, as for a parked page.

Files and words dropped on a page reach it. WinUI's control passes a drag on, but only gets one with `allowDrop`, and it
would go on passing it to a page that is gone. So `WebPage` sets it once the page is there and takes it back when the page
is closed or its browser process ends.

In a tab the person uses, a file chooser is WebView2's own, which is Windows' dialog. It runs on the app's own thread; the
app goes on meanwhile ([PLATFORM_PORTABILITY](../PLATFORM_PORTABILITY.md), "Application and message loop"). In a tab an
agent drives or another device watches, no such dialog opens: a file field's is told as `fileDialog`, and
`showOpenFilePicker`, `showSaveFilePicker` and `showDirectoryPicker` end for the page with an `AbortError` at once. A frame
of another site has a DevTools session of its own, and its choosers are held back there.

A page that asks to share the screen (`getDisplayMedia`) gets WebView2's picker, which only the person at the PC sees. While
an agent drives the tab or another device watches it, `ScreenCaptureStarting` is cancelled, so the page hears
`NotAllowedError` at once in place of waiting for a picker nobody looks at. The Mac refuses it always
([BROWSER_HOST](../BROWSER_HOST.md)).

## 4. Profiles and folders

- The environment's folder is `Browser` in Yardlet's data folder (`%LOCALAPPDATA%\Yardlet\Browser`). WebView2 keeps
  its own folder `EBWebView` there and a folder for each profile in it, and seals cookies with DPAPI.
- A task's profile ([BROWSER_SESSION_ISOLATION](../BROWSER_SESSION_ISOLATION.md)) is a WebView2 profile: the shared one
  is `Default`, a named one `Profile-<id>`, and a temporary one an InPrivate profile that ends with its last page. The
  person picks one in the panel, and makes, renames and deletes named ones in Settings › Browser
  (`BrowserProfileParts.swift`). A task's tabs open again at their addresses when its profile changes.
- A deleted profile is deleted by WebView2 with the pages that use it. WebView2 keeps its folder until its process ends,
  and knows nothing of a profile without a page, so Yardlet also removes the folder itself as soon as it can be renamed,
  which Windows refuses while a file in it is open (`AppBrowser.removeOnceLetGo`). WebView2 keeps a folder for a
  temporary profile too, so the folders no profile is named for go when the app starts (`AppBrowser.tidy`). What a site
  was allowed in a temporary profile, and its zoom, are forgotten with the profile's last page.
- Passkeys are Windows', not a profile's: Windows keeps them for the person's Windows account, and every profile can use
  them, each time with Windows Hello. WebView2 has no setting that keeps them from one profile, so a named profile has no
  passkey switch here. (The Mac's decides whether a profile gets the key Chromium finds its own Touch ID passkeys with.)
  A passkey of Yardlet's own is the password manager's: DevTools' `WebAuthn` answers for it for a minute or two
  ([BROWSER_VAULT_DESIGN](../BROWSER_VAULT_DESIGN.md#44-on-windows)). `WebPagePasskeys` writes in the event log when that is
  attached and detached, and asks again with the next document when a page didn't let it go.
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
