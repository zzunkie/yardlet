# In-window browser (macOS browser host)

How the in-window browser works on macOS: the CEF host process, the panel, input, accessibility, build and signing,
security, known limits and QA. How it works on Windows is in
[WINDOWS_BROWSER_HOST](design/WINDOWS_BROWSER_HOST.md).

## 1. Overview

- Each task (session) has up to 9 browser tabs. Each browser tab is a tab of the side panel on the right, and the
  browser tab the panel shows is the front tab. The agent drives the same tabs through CDP and uses its active tab (usually the front tab)
  when it gives no `tabId`; it does not change the tab the person is using in the panel (section 3, "Tabs" and "The tab
  the person uses", and section 6).
- What a page makes the person deal with (a JS dialog, a file chooser, a passkey or sign-in window, a permission or
  another-app question, a handoff) waits in its tab and shows over the panel that shows that tab. Meanwhile the task's
  row, a mark on the panel tab and one notification say so (section 3, "Tabs that wait on the person").
- Chromium (CEF) runs in a **browser host process** outside Yardlet. The Yardlet executable has no CEF. The host draws
  without a window (off-screen rendering) and hands frames to Yardlet as IOSurfaces, and the Yardlet panel sends input
  to the host.
- When the host ends, all of Chromium's processes and memory go away (only Chromium's copy-cleanup Helper stays a few
  tens of ms longer to delete the temporary copy; section 3, "Shutdown"). A task's tabs stay until the task is archived
  or deleted (as the Codex app cleans up browser pages when it archives a thread), and the host ends 60 seconds after no
  tab is left open.
- Yardlet keeps up to 16 eligible hidden browsers live across tasks. Memory saver also releases idle browsers
  below that limit. The tab keeps its identity, address, title and icon. Its next use opens a fresh browser at that address
  (section 3, "Memory saver").
- VoiceOver and accessibility apps read and operate the page in the panel element by element. The page's accessibility
  tree is turned on only when something asks for it (section 5).
- In Yardlet built without CEF (`swift build`, `swift run`, `swift test`), the browser panel falls back to the existing
  WebKit preview.

## 2. Structure

```text
Yardlet.app
├── Contents/MacOS/Yardlet                                panel, transport, lifetime management (no CEF)
└── Contents/Frameworks/Yardlet Browser Host.app          CEF's main bundle, LSUIElement
    ├── Contents/MacOS/Yardlet Browser Host               Swift + CEF C API, NSApplication subclass
    └── Contents/Frameworks/
        ├── Chromium Embedded Framework.framework         Versions/A layout, shipped app locales only
        └── Yardlet Helper{, (Alerts), (GPU), (Plugin), (Renderer)}.app   LSUIElement, sandbox
```

| Layer | Location | Contents |
|---|---|---|
| Engine (shared across platforms, Foundation only) | `Sources/NativeHarnessClient/BrowserHost/` | `BrowserHostProtocol` (commands and events), `BrowserHostFraming`, `BrowserHostClient` (lifetime, tabs, visibility), `BrowserTab`, `BrowserDevToolsClient` (CDP), `BrowserURLPolicy`, `BrowserAccessibilityTree` (accessibility tree), `BrowserFrameSurfaceCache` (how long received frame surfaces are held) |
| macOS layer | `Sources/NativeHarnessClient/Platform/macOS/BrowserHost/` | `CEFBrowserHostProcess` (process, pipes, IOSurface receiving), `MacBrowserHost` (the app's single client), `BrowserHostView` (layers, input, IME, drag and drop, menus), `BrowserSecureInput` (secure input and input source limits for password fields), `BrowserHostPane` (SwiftUI panel), `BrowserKeyCodes`, `BrowserAccessibilityBridge` and `BrowserAccessibilityElement` (VoiceOver) |
| Mach exchange | `Sources/YardletSurfacePort/` | bootstrap check-in/look-up, sending and receiving IOSurface ports, audit token checks (C) |
| CEF accessibility processing | `Sources/YardletCEFAccessibility/` | `CEFAccessibilityReducer`: CEF accessibility values → the contract's small shape. It uses only Foundation, so it is tested without CEF |
| Host | `Sources/YardletBrowserHost/`, `Sources/YardletCEFBridge/`, `Sources/YardletCEFHelper/` | CEF initialization and handlers, frame copying, command handling, accessibility forwarding (`AccessibilityForwarder`), the renderer's focused field notices (`FocusedField.c`). Compiled only when `YARDLET_CEF_DIR` is set |

Transport is a 4-byte length + JSON over the host's standard input (commands) and standard output (events). The JSON is
Swift Codable's default form `{"<case>": {<fields>}}`, and `BrowserHostProtocolTests` pins its shape. As soon as it
starts, the host redirects standard output to standard error so that text Chromium prints cannot break the event stream.
A message is at most 64 MiB (`BrowserHostFraming.maximumMessageLength`); Yardlet ends a host that sends a longer
one, so the host never writes one (`EventOutput.maximumMessageLength`, the same number): it leaves the event out and
logs `event not sent: <kind> is <bytes> bytes`. A DevTools message too long to pass on is dropped if it is an event
(`devtools event dropped tab=… method=… bytes=…`); a response (`"id"` at its start or end, read without parsing the
whole message) is replaced with a CDP error for the same `id` (code -32000), so the caller fails at once rather than
waiting out its timeout (`devtools response replaced with an error tab=… id=… bytes=…`).
When Yardlet dies and standard input ends, the host ends too. Yardlet does event framing and JSON decoding on the pipe's
serial queue and hands only the decoded events, in order, to the main thread. The CDP message inside a `devTools` event
is JSON of its own, several megabytes for a large page's accessibility tree or `DOMSnapshot`, so a second serial queue
decodes it (`BrowserMainThreadEvents.decodeAndEnqueue`, `BrowserDevToolsMessage`) between the pipe queue and the main
thread. Every event passes through that queue, which keeps their order, while the pipe queue goes on showing frames. The
host reads commands on a thread of
its own and hands each one, in order, to its main thread through the main run loop in its common modes
(`MainRunLoop`), as it does its timers, SIGTERM and the end of input. It never uses the main dispatch queue for them:
Chromium runs the system's print dialog modal inside a block of that queue, which then runs no other block until the
dialog closes ("Printing" in section 3).

**Frame display does not go through the main thread.** The same pipe queue takes the frame event's
IOSurface from the Mach port (`BrowserSurfaceReceiver`) and puts it straight into the layer of the panel showing that
tab (`BrowserFrameDisplay`, the panel view's `contentLayer`) in an explicit `CATransaction`. `BrowserFrameRouter` (one
lock) holds which panel shows which tab, and the main thread changes it when a panel attaches or detaches a tab
(`MacBrowserHost.showFrames(of:in:)` and `stopShowingFrames`). The main thread still receives frame events (for the
agent tools' observers and others), but they are already on screen, so while the main thread is busy a newer frame of
the same tab replaces the earlier one (`BrowserMainThreadEvents`: one frame per tab per delivery, the order of other
events unchanged). The main thread places only the popup layer (`<select>` lists) and frames not yet on screen. This
keeps frames from queuing behind SwiftUI window updates while a task streams. Input still goes through the main thread,
because AppKit delivers it there.

**Previews in the session rail.** For each tab the router holds one preview (`setPreview`) besides the one
panel, and puts the same frame into that layer too, on the same pipe queue (`route`). The preview layer does not change
size; it fits the frame with `contentsGravity` (`BrowserFrameDisplay(sizesLayer: false)`, `BrowserFramePreviewView`). So
that a preview attached late shows at once, the router holds the tab's last frame (`latestFrame`) and lets it go on the
host's `hidden` and `closed`: the router does not hold on to a hidden tab's surface. A preview does not make the tab
visible to the engine: it draws only the frames drawn while the agent uses the tab (`agentVisibleWindow`), and after
that the last frame stays in the preview layer (the card goes away when the turn ends). The tab to preview is the one
the agent used (`BrowserHostClient.onAgentActivity` → `BrowserAgentUse`), cleared at the end of the turn, when the tab
closes (`onTabClosed`) and when the host ends.

The host receives CEF shared textures (`on_accelerated_paint`, IOSurface) (`acceleratedPaint: true` in `.ready`).
`copies` in the stats line is not a CPU copy but a Metal blit (GPU) that moves that texture into the host's IOSurface
ring. Under CEF's contract the texture comes from a pool and goes back to it when the callback ends ("cannot be cached
and cannot be accessed outside of this callback"), so it has to be copied before it is handed on.

## 3. Decisions

| Item | Decision |
|---|---|
| Host lifetime | Session tabs are not closed when the panel closes or the agent stops; they stay until the task is archived or deleted and its tabs are closed (the Codex app cleans up the browser conversation on `thread/archived`, and pages that are not visible only get background throttling). A tab that is not visible is reported to the engine as hidden, which stops drawing; a tab a remote device watches counts as visible while it watches (docs/REMOTE_PROTOCOL.md §15.25, `setRemotelyWatched`), and its page loads if it was discarded or not yet loaded. When the last tab closes, the host ends 60 seconds later (`idleGrace`). Opening the panel again shows the same tab. A released browser reloads its saved address. After the host has died, the task's tabs come back at the addresses they last showed (`rememberedTabs(forSession:)`, including order and the front tab) (`restoreTabs`), and the agent tools find the same tabs again. Only the front tab (or the one the panel is about to show) loads its page, as Chrome loads a restored tab once it is selected; the others are in the strip with their addresses, titles and icons, read as tabs whose page is not loaded (`BrowserTab.pendingAddress`, shown as the memory saver's discarded tabs are), and the host opens each at its address when a panel shows it, a tool names or selects it, or a DevTools call reaches it. Closing one closes it at once (it has no page to ask), and turning the memory saver off does not load it. Loading only the shown tab keeps a task with many saved tabs from starting a renderer for each. Failing that, they open at the addresses saved with the task (the list when there are several tabs, `BrowserPreviewPreferences.tabs` and `selectedTab`, after the app restarts). Closing the task's tabs (`closeTabs(forSession:)`) forgets the addresses. A tab without a panel is not closed on a timer, so a page the agent opened is still there when the person opens the panel |
| Shutdown | End of input (Yardlet ended), the `shutdown` command and SIGTERM all end in the order CEF recommends: close every open browser with `close_browser(force)`, end the message loop after the last `on_before_close` (or after 3 seconds if it does not come), then `exit(0)` after `CefShutdown` (`BrowserHost.shutdown`). With CEF's signal handlers turned off (`disable_signal_handlers`), the host catches SIGTERM and follows this order. The handler is an empty global function (`leaveTerminationToTheSignalSource`), not SIG_IGN and not a closure: a closure written in `main.swift` is isolated to the main actor and traps when the signal arrives on another thread, and an ignored signal is inherited by Chromium's child processes, and Chromium ends its child processes with SIGTERM. SIGPIPE is ignored so that writing an event after Yardlet has ended fails with EPIPE. If it has not ended within 10 seconds (`shutdownDeadline`), the host ends its own process group with SIGKILL (a host started by `Process` leads its own group, and Chromium's child processes are in the same group). When the app quits (`terminateHost`), Yardlet sends `shutdown`, waits up to 5 seconds (`shutdownTimeout`) for the host to end, and ends it with SIGKILL after that (`terminate()`). Shutdown after the grace period (`shutdownHost`) does the same after 5 seconds. `CefShutdown` starts Chromium's code-sign clone cleanup Helper (`--type=code-sign-clone-cleanup`) in a new process group; that Helper waits for the host to end (`getppid() == 1`) and then deletes the bundle copy the host made when it started (section 8). CEF does not pass `--framework-dir-path` or `--main-bundle-path` to this Helper, so the Helper executable (`YardletCEFHelper/main.c`) fills the missing switches with the host bundle's path; otherwise CEF takes the outermost `.app` in the executable path (Yardlet.app) as the main bundle, cannot find the framework and ends with a CHECK (SIGTRAP). When the host ends with SIGKILL, its child processes end on their own when IPC breaks, and only that host's copy remains. The `closed` the host sends for each tab as it ends does not mean the page closed: Yardlet does not accept a `closed` that comes after it sent `shutdown` (`isHostEnding`), and on `terminated` the tab stays as a tab lost with the host (`rememberedTabs`, with its panel tab and saved state unchanged), so quitting the app keeps the task's browser tabs |
| Full-page screenshots | Chromium handles `captureBeyondViewport` in `Page.captureScreenshot` by briefly growing the view to the capture size (`PageHandler::CaptureScreenshot` calls the view's `SetSize`), but in CEF's windowless view `SetSize` and `SetBounds` are empty functions (`render_widget_host_view_osr.cc`), so the surface would stay at the panel's size and the image would repeat the first screen at every multiple of that height. So `fullPage` in `browser_screenshot` draws the tab at the capture size while it captures (`BrowserAgentTools.drawn`): it pins the page's layout viewport at the current size (the view's whole points) with `Emulation.setDeviceMetricsOverride`, `resize`s the tab to the capture size, and after the capture first restores the tab's size and then removes the pin. The pin and its removal are the tab's own (`BrowserTab.holdLayout`, `releaseLayout`): on its DevTools session, outside the page's JavaScript dialogs, and in the order of its emulation changes. Commands go in order over the same pipe, so there is nothing to wait for. Meanwhile 100vh and `innerHeight` stay the same, and the page gets only the one `resize` event that Chromium's capture itself fires. The surface is a GPU texture, and a side over 16,384 device pixels makes the GPU process die (`Invalid size=…, max_texture…`) until the host ends with `GPU process isn't usable. Goodbye.` and every tab is lost. So the capture is cut within that limit and takes the top part (8,190 CSS px at 2x). If the panel is showing that tab, the large frames in between reach the panel, so the panel view clips to its own bounds (`clipsToBounds`). Element (`ref`) screenshots are still taken only within the view |
| Screen size emulation | The person (Viewport in the panel's ⋯ menu) and the agent (`browser_resize`) view a tab's page as a 375×812 phone, a 768×1024 tablet, 1280 × 800, 1024 × 768 or a custom size (the same presets and rules as the Claude app's Browser window). `BrowserTab.emulate` sends `Emulation.setDeviceMetricsOverride` (scale 1; below 768 wide, mobile and deviceScaleFactor 2), `setTouchEmulationEnabled` and `setUserAgentOverride`, and draws the tab itself at that size: when a panel shows the tab, the panel view sends the emulated size with `resize` (`BrowserHostView.emulatedSize`); without a panel the tab sends it, and removing the emulation returns to the earlier size. The panel shrinks the layer holding that frame (`pageLayer`) until both sides fit and places it centered horizontally at the top (`BrowserViewportEmulation.pageFrame`), with `underPageBackgroundColor` and a 1-point divider outside it. It does not shrink with Chromium's `scale` because that factor is not reflected in CDP `Input.dispatchMouseEvent` coordinates, so the agent's clicks would miss. The DevTools session carries the emulation, so it survives new loads. The state lives only in the tab, so when the host starts again the page is responsive again. What the agent set is cleared when its turn ends (`endAgentEmulation`). The tab records a new emulation before Chromium answers, so the panel draws the new size at once; a change of the device metrics that did not go through (a page that drew nothing let it time out, which the callers do not report) leaves them owed (`metricsOwed`), and the tab applies its own again the next time a panel shows it or the agent uses it (`settleMetrics`), so Chromium never keeps an override Yardlet has cleared |
| Cross-site frames | An iframe that site isolation puts in another renderer can be read only through its own session attached to the tab's DevTools session. When the agent tools first use a tab, `BrowserDevToolsClient.attachFrames()` sends `Target.setAutoAttach` (flatten, `filter` iframes only, `waitForDebuggerOnStart` false), and sends the same request to each attached frame so nested frames attach too. `frameSessions` follows `Target.attachedToTarget` and `detachedFromTarget` (removing a detached frame's descendants with it); events from frame sessions do not go into the tab's event log or its observers, and timeouts of those calls do not count as the tab not responding |
| Drawing (power) | A session tab is "visible" to the engine only while a panel **on screen** shows it and for 60 seconds (`agentVisibleWindow`) after the agent uses (or opens) it. Otherwise it is hidden with `was_hidden`, which stops frames and slows the page's timers. Even with a panel attached, if the window is minimized, fully covered by other windows, on another Space, or the app is hidden (⌘H) (`NSWindow.occlusionState` without `.visible`, `BrowserHostView.isOccluded`), the panel reports itself "occluded" (`setPanelOccluded`) and the tab is hidden. The tab stays attached (its lifetime depends on the number of panels), and when it is visible again it gets a new frame. Each time a panel comes on screen with a tab (attaching on screen, or no longer occluded), Yardlet sends `visibility` shown and so asks for a fresh frame, also when the engine draws the tab already (`panelComesOnScreen`): the panel may hold no frame of it (a new view, or one that showed another tab), and a page that does not change draws none of its own. Showing a tab gives its view a new surface (`notify_screen_info_changed`, as Chromium does for a surface evicted while hidden) besides `invalidate`, so the page draws a frame at the view's size at once. The panel's display also places the tab's last frame at once (`showFrames(of:in:)` uses `BrowserFrameRouter.latestFrame` as `showPreviewFrames` does), and the display's sequence counter restarts for the new tab, so a cached frame of a lower sequence than the one last shown is not skipped; the surface on screen stays until the next frame of the new tab replaces it, so the panel does not go blank between tabs. `invalidate` alone only asks Chromium's capture to copy the page's last frame, and a tab hidden between a resize and its first frame at the new size has none: CEF holds the tab's later resizes until it paints a frame of the held size while shown (`hold_resize_` in `render_widget_host_view_osr.cc`), and nothing else asked the page for one, so the panel stayed white until the page changed (a click on it) or Chromium evicted the surface. A shown tab whose engine sends no frame within 3 seconds (`noteIfNoFrame`; a tab whose browser is still being made is left out) gets one line in host.log, `tab shown without a frame tab=… loading=…`, with what the engine did meanwhile: how long it had the tab hidden (`hiddenFor`, `-` when the tab was shown already), the view paints it gave since (`paints`; `unsent` when their copy or the surface's port failed; `letterboxed` for those held back as a resize's letterbox, "Frames during a resize"), its last frame sent (`lastFrame`, how long ago and its size), its viewport and how long ago that last changed, and Chromium's windows over the tab (`windows`, a passkey dialog). The engine is then asked for a frame again; when 3 more seconds bring none and the page is not loading, the host hides and shows the tab in the engine, as Yardlet does when a panel goes and comes, without letting go of its frames (`tab shown again for a frame`); 3 seconds after that, `tab still without a frame`. Showing the tab again while it waits (Yardlet asks every 3 seconds while an agent's screenshot or wheel event waits on a frame, `BrowserHostClient.askForFrame`) keeps the wait and its steps rather than starting them again. A frame after any of these writes `tab painted …s after it was shown tab=… after=asked-again|shown-again|none`, so a panel the engine leaves blank draws without a reload, and the log says which step brought the frame. Every reload writes one line too, `reload tab=…`, so a panel left blank until the person reloads it can be read against the log (`idle-return` QA in section 11). The rule that keeps a tab visible for 60 seconds after it opens applies only to tabs opened without a panel (the agent's tabs). A tab a panel has shown even once is visible only after the agent uses it, so a tab the panel opened hides as soon as the window is covered. Attaching a panel or the agent using the tab again makes it visible before the next command |
| Frame rate | The panel sends the refresh rate of the display its window is on (`NSScreen.maximumFramesPerSecond`) as the viewport's `framesPerSecond` (whenever the size, scale or display changes), and the host matches it with `set_windowless_frame_rate`: 120 on the built-in ProMotion display, 60 on an external LG. A tab without a panel (`offscreenDefault`) defaults to 60. Wheel and key scrolling stay at 60 fps whatever the input rate; this looks like a scroll frame limit on Chromium's side, and the cause is not found yet (section 10) |
| Frame surface lifetime | The host cycles through up to 4 IOSurfaces of the same size for each of a tab's layers (view and popup) (`SurfaceRing`). When the size changes it makes a new ring; when the tab is hidden (`visibility` isHidden) it drops the ring and then sends a `hidden` event; when the tab closes it drops the ring. Whether a surface's port has been sent is remembered for each surface in the ring, so a reused surface ID still gets its port. On the event pipe queue, in event order (`BrowserFrameSurfaceCache` inside `BrowserSurfaceReceiver`), Yardlet drops surfaces of a different size in the same tab and layer, and old surfaces beyond the ring's capacity (4), as frames arrive, and drops all of a tab's (or layer's) surfaces on `hidden`, `closed` and popup-closed events. So a hidden tab uses no surface memory. If the port of the surface a frame names is missing, Yardlet drops that frame without waiting. The host writes the frame event after sending the port, so a port that is missing when the event is read is not coming |
| Frames during a resize | Chromium's capture (`FrameSinkVideoCapturer`) changes the frame size only after the page has drawn at the new size (CEF `OnRenderFrameMetadataChangedAfterActivation` → `SizeChanged`), while the root of the view, the capture source, takes the new size as soon as `was_resized` is called. Frames in between fit the new-size source into the old size, keeping its proportions, and fill the rest with black bars (`content_rect` smaller than the frame), so while the panel's width is dragged the page would shrink and grow. The bridge (`is_resize_letterbox`) does not send such screen frames within 1 second after a size or scale change, and the panel keeps the previous frame. A difference that remains after 1 second (when the page is held at a size other than the view's, as in the agent's full-page screenshot) shows. When a frame held back this way is the last the tab painted, the view is asked for a frame once the size has held a second (`yardlet_cef_refresh_after_letterbox`, on the host's 1-second timer), so a page that does not change shows at its size rather than as the frame before the resize. For software drawing (`--paint software`) CEF gives no `content_rect`, so nothing is filtered |
| Frames while a screenshot is taken | Chromium takes `Page.captureScreenshot` by drawing the page itself at the picture's clip and scale until the picture is copied (`PageHandler::CaptureScreenshot` sets device emulation, `ScreenshotCaptured` puts the earlier one back). The agent's screenshots have one pixel per CSS pixel, so on a tab of scale 2 the page is drawn at half its size in the upper left corner meanwhile, and since the windowless view keeps its size, those frames have the size of every other frame. A panel showing the tab, and the pictures a remote device gets (`RemoteTabBridge` makes them from the tab's last frame), would flash that small page. `ScreenshotHold` in the browser host therefore neither copies nor sends the tab's page frames from the moment a screenshot is sent to the engine until 0.1 seconds after its answer, so the last whole frame stays, and then asks for a frame (`yardlet_cef_refresh`) if it held any back. It lets frames through again when a screenshot takes longer than 2 seconds, or when screenshots without a pause have held the page for 2 seconds. Since a second screenshot sent during the first would take the first one's drawing for the page's own and leave the page small, `BrowserDevToolsClient` sends a tab's screenshots one after another |
| Panels with no size | The panel's view gives its tab a size only while it is in a window and laid out (`BrowserHostView.reportViewportIfChanged`); until then the tab keeps its size. A task's views are kept out of the window while another task shows, and a panel made there (a handoff) would otherwise draw the tab at 1 by 1, which an agent's screenshot and a remote device's picture would show |
| Panels of the same task | A task's views can be drawn twice: kept out of the window while a split view's pane, or a window tab showing the task alone, draws them again. Both panels follow the side panel's tabs, but only a panel whose view is in a window shows its tab: the tab's frames (`BrowserFrameRouter`, one display per tab), events and Chromium's windows go to it (`BrowserTab.panel`). A panel out of every window opens no tab and keeps its tab without showing it; back in a window it shows that tab again, or opens it when it has none (the host ended meanwhile). A panel that lets a tab go clears its handlers, and its view's keyboard speaks for the tab, only while the tab is its own; letting go also unhooks its view from the tab, so a view coming back to a window resized meanwhile does not resize a tab a remote device or the agent sized. Two main windows that show the same task at once both have their panels in a window: the one that showed the tab last shows its page. |
| Developer tools | Chrome's DevTools opens for the tab a panel shows, in a window of its own: Open Developer Tools and Close Developer Tools in the panel's ⋯ menu, ⌥⌘I on the page or in the panel's fields (`MacShortcut.browserDevTools`, a toggle as in Chrome, which Settings › Keyboard shortcuts can change), and Inspect Element (요소 검사) at the end of the page's context menu, which opens it at the clicked element (`inspect`, the menu's view coordinates). The app sends `showDevTools(tab:inspect:over:)` and `closeDevTools(tab:)`; the bridge calls CEF's `show_dev_tools` with an Alloy-style native window and a client of the window's own (`DevToolsWindow` in `YardletCEFBridge.c`, one per inspected tab), so the DevTools browser never takes a slot of the browser table and never reaches the tab handlers. That client opens no pop-ups or other tabs and lets the DevTools browser go only to `devtools:`, `blob:`, `data:` and `about:blank` addresses, so a link or a drop in DevTools cannot take it to a web page. The clients are set up once when the bridge starts (one per possible inspected tab) and reused. A second call while the window is open brings it to the front (and inspects the element, if given). The host shows the window centered over the Yardlet window it came from at 1100 × 760 (within the screen), makes itself an accessory app while it is open so the window can take the keyboard, and gives activation back when the last DevTools window and dialog close. Its title is the front end's own (`DevTools - ‹address›`). `ChromiumWindows` reads the DevTools windows from the bridge (`yardlet_cef_dev_tools_views`) and leaves them out of the Chromium windows it reports (`chromiumWindow`), places and hides, and remembers each DevTools window it has seen until that window is gone, so a DevTools window, closing ones included, never reads to the agent tools as a sign-in, passkey or print window that blocks the page (section 6). When a dialog closes, the host keeps the activation while a DevTools window is open. The host reports `devToolsWindow(tab:isOpen:)`, which sets `BrowserTab.hasDevToolsWindow` and the menu's title. The memory saver does not release the browser of a tab whose DevTools window is open, and a released, closed or ended tab reads as having none. The window closes with its tab, also while it is still being created: closing the tab, releasing its browser, archiving or deleting the task and quitting Yardlet close it first (`yardlet_cef_close_browser`, and the inspected browser's `on_before_close`), and the host waits for it before it quits (`yardlet_cef_open_browser_count` counts it). Host log: `devtools opened|closed|shown tab=…`. QA: `devtools-popout` in section 11 |
| Browser window (pop-out) | The browser in a task's side panel can move to a window of its own: Open in Separate Window, the button beside Open externally in the panel header and the item in its ⋯ menu (`BrowserPopOutWindows`). Only the view moves. The window shows a `BrowserHostPane` for the same task and engine tabs, so the page is neither reloaded nor opened again: scroll, typed text, focus state, the agent's DevTools session, handoff, password and permission bars and every shortcut stay as they were (a panel lets go of a tab and another shows it, as in "Panels of the same task"). A browser pane shows the side panel's browser tab, or the task's latest browser tab while the side panel shows something else (`BrowserPopOutWindows.shownKey`), so the window follows the agent's tab choices and a closed tab while the side panel shows files, review or a terminal. The window's tab strip lists the task's browser tabs; choosing, opening and closing a tab there changes the side panel's tabs, which stay the one list of the task's browser tabs, so the agent's `browser_tab_select` and `browser_handoff` move the window to the tab as they move the panel. While the window is open (`TaskWorkspaceState.isBrowserPoppedOut`, not saved) the side panel shows "This browser is open in a separate window." with Show Window and Dock Back into Panel in place of a browser tab. Dock Back into Panel (the window's header button, its ⋯ menu, the side panel's buttons) and closing the window put the browser back in the side panel, again without a reload. The window closes by itself when the task's last browser tab closes or the task's browser is let go (archive, delete). The window is sized 1100 × 780 beside the window it came from, and its size is not saved |
| Bars above the page | The panel's bars sit in one column between the toolbar (and the find bar) and the page, and take their room from the page, as Chrome's infobars do (`BrowserPanelBarsLayout` in `BrowserHostPane`): the agent's handoff, Page Unresponsive, a permission question, "Open ‹app›?", a file chooser the agent's input opened, the vault's and the wallet's offers, then the panel's notice, in that order. The column takes the height its bars need, up to half the room below the toolbar, and scrolls past that, so many bars in a short window still leave the page half. The page is told its new size as a bar comes or goes; a load changes no size (it shows on the tab and the Stop button). Every bar can be answered or closed except the handoff, which waits for I'm done or Decline; the notice goes after its time (6 seconds, 120 for a passkey wait) or with its ✕. No bar lies over the page, so none hides what the page shows at its top |
| Tabs | Each task has up to 9 tabs (`maxTabsPerSession`) in strip order, one of which is the front tab. Each tab is a tab of the side panel (`browser:<key>`), as in the Codex app. Each tab has a panel key (`BrowserTab.key`), and it opens again with the same key when the tab moves to another task, the host dies or Yardlet restarts. The panel and the engine refer to the same tab by this key (`TaskWorkspaceState.syncBrowserTabs`): a tab the engine opened (the agent's or a page's) becomes a panel tab placed after the tab just before it in the engine, and a tab the engine closed while the host is running drops out of the panel too (tabs closed as the host ends do not drop out; see "Shutdown" above). The browser tab the panel shows is the front tab (`frontShownBrowserTab` → `BrowserHostClient.show`), and when the engine changes the front tab (the agent's selection, a new window opened in front), the panel that was showing a browser tab shows that tab, unless the person is using another of the task's tabs in the panel ("The tab the person uses" below). A new panel tab ("Browser" in the launcher and the + menu, ⌘T on a page, "New Tab to the Right" and "Duplicate" in the tab menu, a link in the conversation) opens an engine tab once its pane is visible (`openBrowserEngineTab`; with no address, an empty tab with focus in the address field and its start page over it, see "Start page" below). A panel tab has the page title (a blank tab, which Chromium names about:blank, is "New tab"), icon (see "Icons" below) and a loading spinner; there is no tab strip inside the browser pane. Closing a tab in the panel closes its page (closes the engine tab), and the panel goes to the tab used before it, as with other panel tabs; the panel closes only when all its panel tabs are closed. When the front tab closes in the engine, the tab that moves into its place comes to the front, or the one before it if there is none (Chrome). Up to 10 closed tab addresses per task reopen in a new panel tab with ⌘⇧T. When the panel switches the tab it shows, the pane's frame route (`BrowserFrameRouter`), accessibility and event handlers move to the new tab (the pane stays, so keyboard focus stays), and the tab that was in front is reported to the engine as hidden (if the agent used it within 60 seconds it stays visible for that time, as in the Claude app: "Background tabs keep running while you drive them"). Saved: each tab's key, address and title (`BrowserPreviewPreferences.pages`); a tab with no address is not saved; on restore, blank tabs are removed when addressed tabs are present, and when only blank tabs remain at most one is kept (the one that was shown, or the first); a blank tab that was open when the host terminates drops out of the panel. When the task state is first read and the engine has neither open nor lost tabs, the saved tabs are passed to `rememberTabs` with their titles and icons and come back together when the panel shows one of them or the agent first uses them (`restoreTabs`): the tab shown loads, the others load when shown or used ("Host lifetime" above). For new windows a page asks for, see "New windows" below |
| Number of tabs | One browser host holds the tabs of every task, and the pop-ups of their pages, as browsers. The bridge's browser table (`kMaximumBrowsers`) has 256 slots, and the request context table 32 more than that. When the slots are full, `create_browser` returns -1, and the host tells only that tab with `failed(message:tab:limit:)` and writes `tab not opened tab=… reason=limit` to host.log. If Chromium cannot create the browser it is `reason=chromium`, and if the profile is not read within 20 seconds the host gives up on the tab (`yardlet_cef_cancel_waiting_browser`) with `reason=profile`. DevTools calls waiting for that tab are answered at once with that reason. The app remembers the tab as `BrowserTab.openFailure`. That tab's DevTools calls fail at once without going to the host, the agent tools fail at once with that one reason ("This tab could not open: …"), and the tab list adds `Could not open: tabId "…"`. `browser_navigate` opens the tab anew as the same panel tab (the same `replace` as for a tab that is not responding). When the panel shows the tab (even if it shows it only after the failure), it shows "The browser has too many tabs open. Close a tab in this or another task, then try again." (for another reason, "This tab could not open: ‹reason›") on the "Page unavailable" card. "Try again", reloading and entering an address open the tab again in its place (only that tab, like Chrome's error page and reload). QA: `many-tabs` in section 11 |
| New windows | A page's permitted new window becomes a windowless CEF browser in the opener's profile and a task tab. Chromium preserves its original opener and `noopener` semantics. CEF's `user_gesture` includes Chromium's transient activation, including asynchronous calls before activation expires; Yardlet adds no timer. Requests without activation are cancelled (`window.open` returns `null`) unless the profile allows pop-ups for the top-level site. The host disables Chromium's built-in popup blocker so its callback can report blocked requests. The address-field menu lists up to 25 requests per page. Selecting one opens its recorded URL in an independent browser in the same profile, without calling page JavaScript and without `window.opener`. CEF does not expose the original POST body or opener-suppression bit in its popup callback, so Yardlet cannot faithfully restore the original request. For a payment or sign-in that needs an opener or a POST submission, allow the site and retry the original page action. “Always allow pop-ups from this site” uses the profile's Chromium POPUPS content setting. “Stop allowing pop-ups from this site” removes the exception by restoring DEFAULT; the menu stays available while allowed. Requests expire with their source document or frame, renderer termination, or tab close. Full browser capacity keeps a request available for retry. Agent ownership and remote download restrictions propagate through popup chains and menu approval; local input in the new tab ends inherited restrictions. Window size requests are ignored because popups appear as tabs. A link the person opens in a new tab (a ⌘-click or a middle click opens it behind, ⇧⌘-click in front, a ⇧-click as a tab in front) reaches the host as a navigation with that disposition (`OnOpenURLFromTab`), not as a new window, and Alloy would load it in the same tab; the host passes it on as a new window it made no browser for (`newWindow`), so it opens as another tab of the task as such a window does, in the opener's profile, within the task's tabs, and the new tab's navigation meets the URL policy. An address that carries a value the vault filled is refused, another app's address asks as a click on it does, and a `data:` address or a web page's link to a `file:` one opens nothing. The agent tools report blocked URLs in their result. `window.close()` closes a page-created task tab. |
| Moving tabs | Tabs on the new-task screen belong to the draft's workspace ID (`TaskWorkspaceStore.draftID`), and when the task sent from that screen is created, they move to that task one tab at a time (`move(_:toSession:select:)`, `moveTabs(fromSession:toSession:)`). Only the client's ownership changes (`BrowserTab.session`, strip order, front tab) and nothing is sent to the host, so the pages and their state stay as they are. The tab keys stay too, so the panel tabs the task takes over are the same tabs. Moved tabs do not go into the closed-tab list; they are appended in the same strip order, and the draft's front tab becomes the task's front tab. Tabs are not moved into a task that has 9 tabs. Tab addresses the draft lost when the host died (`rememberedTabs`) are handed to the task too. QA: `--ui-fixture-browser-check-only=draft-handoff` |
| The mailbox's panel | Links chosen in mail, and the mailbox's Open in Gmail and Open in Outlook, open in a browser panel beside the thread (`AppModel.openMailLink`, `MailWorkspace`), not in the task the window showed last, where that task's agent could read a sign-in link or an invoice with its browser tools. Its tabs belong to a workspace ID of their own (`TaskWorkspaceStore.mailID`), as the new-task screen's do, that no task and no agent has: the agent tools act only on their task's session, the task's row and notifications leave its waits out (what a page waits on shows over the panel and on its tab), and nothing moves its tabs to a task. They open in the default profile, having no agent and no task (see "Profiles" below). The panel is the side panel's tab strip and browser pane with browser tabs only: its + opens a new tab, and closing the panel closes its pages, since the mailbox has no button that shows it again. It is kept in memory only, never saved, and turning the mailbox off closes it and its pages (docs/MAILBOX.md, "Links") |
| Icons | When CEF reports the page's icon addresses (`on_favicon_urlchange`), the host downloads the first one with `download_image` (as a favicon, so it neither sends nor receives cookies; 16 DIP, up to 2x) through the browser's own network and cache, and sends the PNG from `get_as_png(2.0)` in a `favicon(tab:url:png:)` event (empty data if the download fails). Each download gets its own callback that knows its tab, freed when its reference count reaches 0. Yardlet keeps the icon in `BrowserTab.favicon` and calls the tab observers, and clears it when the address changes to another host (site). It is not saved |
| Page errors | "Unavailable" in the panel header and the error card attach only to the visible tab, and only to the navigation that failed. A main-frame `loadError` (except -3 `ERR_ABORTED`) becomes a card when its address commits: an `address` to that address, or the `loadEnd` with status 0 that Chromium sends for the error page (CEF 154 sends no address change for an error page; QA `load-errors`). If loading ends without a commit (the previous page stays), there is a "Could not open ‹address›." notice instead of a card. An error that comes after loading has ended belongs to a navigation already replaced, so it is dropped. The card is cleared by a commit of another address (`address`, including history.pushState) or by a `loadEnd` with an HTTP status (a reload succeeded), and stays through the error page's own follow-up loading (`loading` → -3 → end). Showing another tab clears it. The host's `failed` carries a tab (`failed(message:tab:)`, a tab whose browser could not be created) and goes only to that tab; only a `failed` without a tab goes to every tab. A tab that could not receive a CDP message (an agent call to a tab that is gone) gets a DevTools error answer (-32001) for that call's `id` instead of `failed`, so the call fails at once and healthy tabs show nothing. Diagnostics: for each main-frame load error the host writes one line to host.log, `load error tab=… code=… host=…` (host name only, no path or query), and one line `devtools message refused tab=…` |
| Not responding | A tab's page is not responding when one of two facts holds: Chromium's hang monitor finds that the renderer has not handled input for 15 seconds, or a DevTools call the renderer answers (the navigation calls `Page.navigate`, `reload` and `navigateToHistoryEntry`, the history `getNavigationHistory`, and every call outside `Target.` and `Browser.`) got no answer in time and neither did a call it answers at once sent right after (`Runtime.evaluate` of `0` within `BrowserHostClient.rendererCheckWait`, 5 seconds) (`BrowserTab.unresponsive`: `.hangMonitor` and `.unanswered(method:)`). A call can be late on its own while the renderer answers everything else (a promise it awaits, a frame to draw); that check keeps such a page from reading as not responding. Neither a late call nor that check counts once the main frame's navigation under way has sent its request: Chromium holds DevTools calls to the page from then until the navigation ends (`RenderFrameDevToolsAgentHost::DidStartNavigation`), so a page waiting for a slow server is no page that does not respond. The host says when the request goes out with `navigationRequest(tab:)`, from `on_before_browse` (Chromium's `WillStartRequest` and `WillRedirectRequest`, after the page's beforeunload handlers returned) for the main frame when it lets the request through, and the tab notes where its DevTools event log stood (`BrowserTab.navigationHoldsCalls`: the main frame's latest `Page.frameStartedNavigating`, with no commit or stop after it, came before that mark). While the beforeunload handlers run, the page answers, and the check counts as ever. Chromium does not call `OnRenderProcessUnresponsive` for a tab with a DevTools session attached (Yardlet's tabs have one, for the agent and accessibility) (`IsDebuggerAttached` in `WebContentsImpl::RendererUnresponsive`), so the host reads `is_render_process_unresponsive` for each open tab every second and sends `responsiveness(tab:isResponsive:)` when it changes. For a tab where the callback does come, the host holds on to that callback (wait and terminate in the `unresponsive(tab:action:)` command). The panel shows Chrome's "Page Unresponsive" bar with "Wait" and "Reload", and the header status is one line: "Not responding" > "Crashed" (see "Renderer exit" below) > "Unavailable" > "Loading" > "Ready" (the error card is hidden while the page is not responding). Wait hides the bar for 15 seconds and shows it again if the page still does not respond (Chrome's Wait). Reload, and the agent's `browser_navigate` to a tab that is not responding, open the tab anew with the same key, position and front state (`BrowserHostClient.replace`: if a callback is held, it ends the renderer first, then closes and opens; QA `unresponsive`). The state clears when the page responds (`responsiveness` true), when the renderer ends (`pageCrashed`) or when an answer comes to a call the renderer answers. The host log has `renderer unresponsive|responsive tab=…` |
| Renderer exit | When a renderer ends (CEF `on_render_process_terminated`), the host writes one line to host.log, `renderer ended tab=… status=… code=…` (`status` is crashed, oom, killed, abnormal and so on; `code` is the exit code, the signal number for a crash), and sends `pageCrashed(tab:reason:status:code:)`. `reason` is the error code of Chrome's error screen, named by the host (SIGTRAP, SIGSEGV and so on, Out of Memory; signal numbers differ by platform, so the host names them, not the engine). The tab keeps `BrowserTab.crash` (`BrowserTabCrash`) until the next load starts. The panel gets the header status "Crashed" and a card in the Codex app's wording ("This page crashed", "‹host› ended unexpectedly. Error code: ‹code›", Reload), and the agent tools get the fact at the end of a result ("This tab's page crashed: its renderer ended (error code ‹code›). …") and a line `Crashed: tabId "…" (‹code›)` in `browser_tab_list`. Input stamped earlier than its page opened can end a renderer, which is why the host stamps input itself (section 4, "Input timestamps") |
| Memory saver | Yardlet budgets 16 live hidden browsers across tasks. When over budget it releases the least recently used eligible tabs first. Protected tabs can temporarily take the count above 16. The optional Memory saver additionally releases hidden tabs in the selected task after 6, 4 or 2 hours (Moderate, Balanced, Maximum), with the usual revisit protection. Other tasks have a 45-minute idle timeout; Home and Mail count as selected while a window shows them, and so does a task whose browser is in a window of its own. Unseen agent tabs qualify 10 minutes after both hiding and the turn ending. A completed scheduled run releases its hidden agent tabs when its browser panel is not visible. Critical memory pressure selects the oldest eligible tab hidden for at least 10 minutes every 5 seconds. |
| Eligibility | The app keeps visible tabs, active agent turns, personal edits, downloads, handoffs and prompts. The host checks browser signals and asks every frame about media and changed forms. Capture, audible playback, a document that started audio (unless the tab is muted), a POST entry, PDF content, or an unreadable frame protects the tab. A changed form protects a tab unless the agent opened it and the person never interacted. HTTP, HTTPS, data and local file pages qualify. Notification permission protects against proactive release. A changed title or favicon postpones idle release for ten minutes. |
| Reopening | Yardlet closes the individual CEF browser, including its frames. Other tabs sharing its renderer continue running. The tab stays in its strip with its ID, address, title and icon, just like a lazily restored tab. Selecting or using it creates a new browser at that address. Its former in-page state and back/forward entries end with the browser. Turning Memory saver off reloads tabs released by its idle sweeps. The global budget still applies. |
| Passkeys (WebAuthn) | Chromium's own WebAuthn is used (windowless tabs too, in the Alloy style on top of Chrome's bootstrap). A windowless tab has no parent window, so Chrome's passkey dialog (Views `AuthenticatorRequestDialogView`) shows as a separate window of the host (`NativeWidgetMacNSWindow`). Which tab the window belongs to, where it shows and who closes it are set by "Chromium's windows and tabs" below. What shows: the phone and tablet passkey sheet (hybrid: QR code + Bluetooth) and the USB security key sheet (registering end to end with a real phone or key has not been checked). Which sheet shows first when the site has no passkey anywhere is decided by Chromium 154's `AuthenticatorRequestDialogController`, with the same rules as Chrome (QA `--ui-fixture-browser-check-only=passkey`). (1) A conditional request shows no window, even when the person clicks the sign-in field. (2) An immediate request (empty `allowCredentials`, "Sign in with a passkey") goes straight to the QR sheet without a list when the phone is the only choice ("single mechanism" in `IndexOfGetAssertionPriorityMechanism`). The Touch ID profile authenticator drops out of the list when it reports no credential for the site (`PopulateMechanisms`), and when Bluetooth is on, the USB security key becomes a button inside the QR sheet. Chrome adds iCloud Keychain as one more entry, and so shows a list first ("iCloud Keychain", "A different phone, tablet or security key"), only when it lacks permission to read iCloud passkeys. This host has no iCloud Keychain, so that difference remains; changing it would mean changing that decision code (it is not in settings, feature flags or the CEF API). What brings this Mac's own passkey (Touch ID) first instead (from Chromium 154's `device/fido/mac/credential_store.mm`, `authenticator.mm` and `AuthenticatorRequestDialogController`): the Touch ID authenticator stays in the request only when it holds a credential for it. It looks up the keychain items of its access group whose label is the request's RP ID sealed with the profile's `webauthn.touchid.metadata_secret`. When the site lists the account's credentials (`allowCredentials`, as a site's passkey step after the email does), only listed IDs whose transports are empty or include `internal` count (Chromium reports `internal` for these passkeys when they are made); with an empty list, only discoverable ones count. A match with a list goes straight to Touch ID with no sheet (`HideDialogAndDispatchToPlatformAuthenticator`, when the site requires user verification or the Mac has a fingerprint reader; otherwise the account is shown first), a match with an empty list shows the account to confirm, and no match drops Touch ID, so a request for an account whose passkeys are on a phone, or one this Mac holds a passkey for on another site only, opens straight on the QR code (with Bluetooth on). Whether the person typed the email first matters only through which account's credentials the site then lists. Touch ID being available at all needs only the entitlement, a device owner check that the login password also passes (`LAPolicyDeviceOwnerAuthentication`, so a closed lid does not turn it off) and the Secure Enclave; without the matching group the host logs "Touch ID authenticator unavailable because keychain-access-group entitlement is missing or incorrect" for every request. All profiles share the default profile's metadata secret (see "Profiles" below), so a passkey made in one task's tab is found in every other. These passkeys carry Chromium's AAGUID `b5397666-4885-aa6b-cebf-e52262a439a2` (branded Chrome uses another), which a site's passkey list may name "Chromium Browser" (the passkeydeveloper AAGUID list), not "Chrome on Mac". When the site's list also names `hybrid`, as sites' lists do, the same decision leaves the phone and so the QR sheet (the "Sign in with a passkey" case above); QA `passkey` (section 11) replays the rest of this decision. (3) For creation (no `authenticatorAttachment`), on a Mac with iCloud Drive on, Chromium puts iCloud Keychain first (`ShouldCreateInICloudKeychain`, `WebAuthenticationICloudKeychainForInactiveWithDrive` on by default, `IndexOfMakeCredentialPriorityMechanism`); this host has no iCloud Keychain, so the next in line, the phone QR, would come first and Touch ID would be behind "Save another way". So the host turns off Chrome's own setting `webauthn.create_in_icloud_keychain` whenever a request context is ready (`on_context_initialized` for the default profile, `on_request_context_initialized` for task profiles) (`set_windowless_preferences`, CEF `set_preference`). Then Touch ID (`Transport(kInternal)`) comes first, so the "Create a passkey in your Chrome profile" sheet (`kChromeProfileCreatePasskey`, "Continue" and "Save another way") shows first, and the QR appears only when chosen from "Save another way". In a build without Touch ID it is the QR. Chromium uses Bluetooth only if the Info.plist of the app that started the host (the responsible app = Yardlet) has `NSBluetoothAlwaysUsageDescription` (without it, "Cannot use Bluetooth because the responsible app … does not have Bluetooth metadata", and then only the security key sheet). So it is in both Yardlet.app and the host (`Packaging/Info.plist`, `Packaging/CEF/BrowserHost-Info.plist`, Korean in `ko.lproj/InfoPlist.strings`), and macOS asks for Bluetooth permission on first use. The dialog waits until the time the requesting site set, so the person must be able to see and close it. The host is normally not activated (`.prohibited`), so when a dialog appears (it also checks every second, because a window that appears behind another app's window gives no notice) the host switches to being able to activate (`.accessory`) and sends `chromiumWindow`. Yardlet places that window over the panel showing that tab (see "Chromium's windows and tabs" below), and when a newly placed window appears it follows the `ChromiumWindowPresentation` rules. If Yardlet is in front, it hands over activation (`activate(from:)`) so the window becomes key (security key PIN, Esc). If Yardlet is not in front (the agent pressed the button, or the person is in another app), it does so the next time Yardlet comes to the front, and after that it only raises the window without making it key. When no placed window is left, the host hands activation back to Yardlet (`ChromiumWindows`). The agent tools of the task that owns the tab add to their results that a dialog is open, with its title and tab id, and can close it with `browser_handle_dialog` (accept false) (`closeChromiumWindows(tabs:)`: sends Esc only to those tabs' windows and closes any still there after 0.5 seconds → the page gets `NotAllowedError`). When the page navigates, to another site or within the same site, the window closes as in Chrome (`WebContentsModalDialogManager::DidFinishNavigation`, the requesting document is gone). For a request that wants only this device's passkeys (transports `internal` in `allowCredentials`, `hints: ["client-device"]`, `authenticatorAttachment: "platform"`), there is, as in Chrome, a "No passkeys: this device has no passkey for …" or "Your device can't be used on this site" sheet with only "Close". A conditional request (`mediation: "conditional"`) waits without a window (per the spec; (1) above). `passkeyPlatformAuthenticator` in `getClientCapabilities()` is true with hybrid alone (the spec: "locally and/or via hybrid transport"), so it is true without Touch ID. Touch ID (Chromium's profile passkeys) is on in builds signed with the browser host's Developer ID profile, whose host's CEF constants and `keychain-access-groups` are `<team>.com.zzunkie.webauthn` and `…-uvk` (section 7). Releases are built this way; a build without the profile, such as a local or QA build, shows the QR first. What does not work is iCloud Keychain passkeys. Touch ID turns on only when the browser process's `keychain-access-groups` entitlement contains, letter for letter, the group fixed when CEF was built (`MAC_TEAM_IDENTIFIER_STRING "." MAC_BUNDLE_IDENTIFIER_STRING ".webauthn"` in `chrome_web_authentication_delegate.cc`, `containsObject` in `keychain_util.mm`), and the CEF distribution's group is `.org.chromium.Chromium.webauthn` with no team ID, which no profile can allow (hence the rewrite in section 7). With `com.apple.developer.web-browser.public-key-credential` (Apple approval), iCloud Keychain goes through AuthenticationServices, but that discovery is created only when the web content has an NSWindow (`fido_discovery_factory.cc` `MaybeCreatePlatformDiscovery`). `GetNativeView()` of a CEF windowless tab is empty, so approval alone is not expected to turn it on (based on the source, not checked by running it). `isUserVerifyingPlatformAuthenticatorAvailable()` is true only in builds with Touch ID on |
| Vault | What the agent vault ([BROWSER_VAULT_DESIGN](BROWSER_VAULT_DESIGN.md)) relies on in this host (checked by `run-check.sh … --ui-fixture-browser-check-only=vault`): (1) The CDP `WebAuthn` domain exists. With `WebAuthn.enable` and `addVirtualAuthenticator` (ctap2, `internal`, resident key, user verification, automatic presence), `navigator.credentials.create()` on `localhost` completes without a dialog (`authenticatorAttachment: platform`), `WebAuthn.credentialAdded` arrives, and `getCredentials` gives the private key. Putting that credential into a new authenticator with `addCredential` makes `get()` succeed, and `credentialAsserted` arrives. While the authenticator is attached, the tab's other authenticators (Touch ID profile passkeys, the phone) are not used, so the vault attaches it only briefly. (2) `Accessibility.getFullAXTree` gives a password field's value as one • per character. (3) A value set in an isolated world (`Page.createIsolatedWorld`, name `yardlet-vault`) with the native `value` setter and `input` and `change` is accepted both by ordinary forms and by fields that hold their value React-style (that field's `input` event has `isTrusted: false`). `Page.addScriptToEvaluateOnNewDocument` and `Runtime.addBinding` (`executionContextName`) with the same name enter the same world, so the person's sign-in submission is received only through that world's binding (`Runtime.bindingCalled`). (4) Chromium's password manager does not store passwords (`logins` in `Login Data` stays empty). Chromium's autofill history (`autofill` in `Web Data`) would keep values of plain text fields, such as a user name or digits typed into one-character code fields without `autocomplete`; with address autofill off (see "Autofill save offers" below) it stays empty, as does `credit_cards`. (5) In a `Page.captureScreenshot` (PNG) image of an off-screen rendered tab, Vision `VNDetectBarcodesRequest` reads a page's two-step verification setup QR and a Google Authenticator-style export QR. |
| Profiles | Tasks share the default profile; the person can put a task in a named profile or a temporary one ([BROWSER_SESSION_ISOLATION](BROWSER_SESSION_ISOLATION.md) section 12). A child task inherits its parent's profile choice through the ancestor chain. When the `open` command has `profile` (`key`, `seedFrom`, `kind`, `passkeys`), the host opens the tab in a `CefRequestContext` whose `cache_path` is `Browser/Profile-<UUID>` for `kind` `named`, or empty for `kind` `ephemeral` (an off-the-record context of its own per key, with `persist_session_cookies` off and a random Touch ID passkey key in place of the default profile's); tabs with the same key share one context, released when the last tab closes, which ends an ephemeral one's cookies and storage. Chromium opens only folders directly under the root cache as disk profiles and turns other paths into in-memory profiles ("Cannot create profile at path" in `chromium.log` and `host.log`). Disk profiles are read asynchronously, so a tab for a profile not yet read is created after `on_request_context_initialized` (`yardlet_cef_create_browser` returns 2 and reports with `YardletCEFEventProfileReady`). When a folder is newly created, the host puts in the default profile's Touch ID passkey key (`webauthn.touchid.metadata_secret`, unless `passkeys` is false). A named profile's new folder starts empty. The copy puts cookies in the shape Chromium stored them: host-only cookies stay host-only, with the domain left empty, and partitioned cookies are left out because CEF does not take a partition key, so `__Host-` cookies survive and account sites do not answer with `CookieMismatch` ([BROWSER_SESSION_ISOLATION](BROWSER_SESSION_ISOLATION.md) section 8). Navigation and DevTools messages that come while waiting for the profile or while copying are deferred until after. If the profile is not read within 20 seconds, the host gives up on the tab and reports it as a tab that could not open (see "Number of tabs" above). A tab's request context is fixed once it opens, so when the person changes a task's profile its tabs open again in it (`BrowserHostClient.reopenTabs`). The `importCookies` command replaces the chosen sites' cookies in one profile with cookies the person imported from another browser: it first deletes that site's cookies, puts the new ones in through the same insertion path, and answers with `cookiesImported` ([BROWSER_SESSION_ISOLATION](BROWSER_SESSION_ISOLATION.md) section 10). Tabs without `profile` (tasks in the shared profile, tabs without a task, the new-task screen's and the mailbox's panels) use the default profile `~/Library/Application Support/Yardlet/Browser/Default`. Session cookies are saved too (persist_session_cookies), so sign-ins survive a host restart (the same for named profiles) |
| Cookie encryption | When the host starts, it checks its own signature (`CookieKeychain`, Gatekeeper's Developer ID requirement). With Developer ID, it derives the key from the login keychain item "Chromium Safe Storage" (a random password), as Chromium does by default. That item trusts the signature of the host that created it, so updates signed with the same Developer ID do not ask. Ad-hoc and Apple Development builds, and `YARDLET_BROWSER_KEYCHAIN=mock` (QA runs), use the mock keychain (`--use-mock-keychain`, the fixed password `mock_password`). This is because an ad-hoc signature differs from build to build, so the login keychain permission window would appear every time; the price is that any program that can read this user account's files can decrypt the cookies. Which one is in use is recorded in the "cookie key in …" line at the top of host.log. The two keys differ. Cookie values are `v10` + AES-128-CBC (PBKDF2-SHA1 with 1003 iterations, salt `saltysalt`), and cookies that fail to decrypt are not read (`sqlite_persistent_cookie_store.cc` `kDecryptFailed`). So switching from mock to Developer ID (or back) signs the built-in browser out of every site once. There is no code to migrate existing cookies (it would have to rewrite the user's profile database) |
| Autofill save offers | When a form containing a card or an address is submitted, Chromium's autofill shows a Chrome bubble offering to save it, and that code (`SaveCardBubbleControllerImpl::DoShowBubble`, `AddressBubblesController`) fetches the tab's Chrome window without checking. A windowless tab has no such window, so the browser process would read a null pointer and the host would end along with every tab (a payment page is enough). In the same place as the passkey setting (`set_windowless_preferences`, whenever a request context is ready), the host turns off Chrome's own settings "Save and fill payment methods" (`autofill.credit_card_enabled`) and "Save and fill addresses" (`autofill.profile_enabled`). Then autofill does not extract cards, addresses or IBANs from submitted forms (`FormDataImporter::ExtractFormData`) and offers nothing. With the address setting off, form history (autocomplete, `autofill` in `Web Data`) is not kept either. Autofill's suggestion list appears only when the tab's view is inside a window (`CanShowRootPopup`), so it does not appear in a windowless tab (based on the source) |
| Locale | If Yardlet's first language is Korean (the system's, unless Settings › General › Language chooses one), the Chromium UI locale is `ko` and Accept-Language is `ko-KR,ko,en-US,en`; otherwise `en-US` |
| URL policy | Only http, https, file, about and data open. Typed addresses, page links, redirects, script navigation and form POSTs (including 3-D Secure, which goes to another site and back), new windows and the agent's CDP `Page.navigate` are all filtered against the same list in the host's `on_before_browse` (the first address of a new window in `on_before_popup`). A blocked address shows a notice in the panel. Other apps' addresses (`mailto:`, `tel:`, `zoommtg:`, `slack:` …) go to "External app addresses" below instead of a notice. Chromium's own addresses (`blob`, `chrome`, `chrome-extension`, `devtools`, `view-source`, `ws` …), addresses Chrome does not hand to other apps (`kDeniedSchemes` in `external_protocol_handler.cc`: `javascript`, `data`, `file`, `shell` …) and single-letter schemes (Windows drives) are blocked with a notice (`is_external_scheme`). The address field and the agent's `browser_navigate` open only the five. The address field opens input that is not an address as a Google search (the default search engine of Chrome's address bar, `BrowserURLPolicy.addressFieldURL`). A local HTML, HTM or XHTML file opens as a `file:` page in a new tab of the task from "Open in the browser panel" in a conversation file link's menu and in the Files panel's header and file menu (`WorkspaceFileLocation.webPage`): read from where a click on the link reads it, without the line a source link points at, and only for a file on this Mac |
| Address suggestions | While the person types in the panel's address field, a list under it suggests pages and searches as Chrome's omnibox does (`BrowserAddressAutocomplete`, `BrowserAddressRanking`); the list runs from the field's start to the panel's edge, so a narrow panel still shows titles and addresses. The rows are what was typed (the address, or a Google search shown as "‹text› – Google Search"), pages from the history, past searches and Google's suggested searches: at most 8 (10 when no page is among them), the first row first, then searches before pages, as `AutocompleteResult::SortAndCull` orders them. The scores are Chromium's. A page typed before completes the text inline, selected after the caret (a host typed once, another page typed twice, `HistoryURLProvider::CanPromoteMatchForInlineAutocomplete`; relevance 1413, above what-you-typed's 1203 and a verbatim search's 1300). Other pages must match every typed word at a word start of the address or title (in the host also inside a word) and score by where they match and by how often and how recently they were visited (`ScoredHistoryMatch`: the last 10 visits, a typed one worth 1.5, recency from 1 down to 0.1 over a year, buckets 550–1399); a page counts once it was typed, visited four times or seen in the last 3 days. Past searches that start with the text come from the history's results pages (`SearchProvider::CalculateRelevanceForHistory`). There is no completion right after deleting, with the caret before the end, or while an input method composes. Keys as in Chrome: ↑ ↓ and Tab ⇧Tab move through the rows, wrapping around, and put the row's text in the field; Return opens the selected row; Escape first goes back to the first row, then closes the list, then shows the page's address again all selected, then gives the page the keyboard; ⇧fn⌫ (Shift-Delete) and a row's × remove a page or past search from the history. A click opens a row. **History:** one for every task's tabs (`BrowserAddressHistory`, `Browser/AddressHistory.json`), as Chrome keeps one per profile: task profiles keep sign-ins apart, and the pages are the person's. Each page a tab commits is a visit (`BrowserHostClient.noteHistory`), typed when the person opened it from the address field; the same address again (a reload, a move within the page, a restored or woken tab) and an error page are not. User names and passwords in an address are dropped, a Google results page counts as its search, and visits older than 90 days (Chrome's `kExpireDaysThreshold`) and pages past 5000 are dropped. The file is sorted, encoded and written off the main thread a second after the last
change and when Yardlet quits (`StateFileWriter`). Chromium's own `History` in each profile is not used: CEF opens every address as typed, the agent's and restored tabs' too, and its C API neither reads nor deletes from it. The agent tools do not read this history. **Another browser's history:** "Import from Another Browser…" can bring a Chromium or Firefox profile's visits into this history under the same rules (at most 90 days and 5000 pages, no user names or passwords, a Google results page as its search, typed as that browser recorded it), read off the main thread and merged at once: a page or search Yardlet has takes the other's visits beside its own. The file keeps each imported profile's newest visit (`imports`), so importing the profile again adds only later visits ([BROWSER_SESSION_ISOLATION](BROWSER_SESSION_ISOLATION.md) section 10). **Search suggestions:** Settings › Browser "Autocomplete searches and URLs" (Chrome's `search.suggest_enabled`, on by default as in Chrome). While it is on, what is typed goes to `https://www.google.com/complete/search?client=chrome&ie=UTF-8&oe=UTF-8&hl=…&q=…` at most once every 100 ms (`kDefaultMinimumTimeBetweenSuggestQueriesMs`), from Yardlet rather than the page's profile, with no cookies and no cache, so the suggestions are not personalized as a signed-in Chrome's are. An address that may be private is not sent: a path, a scheme other than http(s), a user name, a port, a query or fragment, or an https address's path (`IsQueryPotentiallyPrivate`). Off, nothing is sent and history suggestions stay, as in Chrome. Turning the setting off leaves only its value; removing the feature leaves `AddressHistory.json` in Yardlet's browser folder |
| Start page | A tab with no page shows a start page over its blank page, as Safari's and Chrome's do, and as the Codex app shows its New tab page over a blank browser tab. Yardlet draws it (`BrowserStartPage`), not the page, so the agent's browser tools read nothing of it (`browser_snapshot` reads `about:blank`), and the address field keeps the keyboard. It shows while the tab is blank (`BrowserHostPaneController.isBlankPage`) and the tab has no error, crash or unanswered page; it goes as soon as the person enters an address or picks a page on it, and when the agent's or the page's navigation commits; an address that opens no page (a download) brings it back. It offers two lists, and with neither it says to enter an address, as the Codex app's "Start browsing". **Pages in this task:** the pages the task's tabs showed (`TaskBrowserTabs.visited`): those of closed tabs first, the latest closed first, then the pages a tab moved on from, the latest first, never one a tab of the task shows; at most 6. A tab counts each page it commits once (`TaskBrowserTabs.update`, which records the tab's `lastPageURL` and title, so an address or title that carries a value the vault filled is never kept), web pages and files only, without a user name or password. The task keeps its latest 20 in its snapshot (`BrowserPreviewPreferences.visited`), so they go when the task is deleted, and move with the new-task screen's tabs to the task it starts. **Frequently visited:** up to 8 sites from the address field's history ("Address suggestions" above), four to a row as in Chrome: one tile per site (host and port, `www.` aside) for its most visited page, the sites ordered by how often and how recently their pages were visited (`BrowserAddressHistory.topSites`, the same frequency as the suggestions). A row shows its page's icon, and a tile its page's or else its site's, from the tabs since Yardlet started (kept in memory only, `BrowserAddressHistory.noteIcon`); without one, a row shows a globe and a tile the site's first letter. A page or site picked opens in this tab, as a Chrome tile does. A row's menu has "Remove from list" (the task's list), a tile's "Remove from history" (every page of that site leaves the address field's history, as ⇧fn⌫ removes one). **Launcher:** the side panel's launcher (the panel's first screen, and "All Tasks…" over the tabs) offers the same pages of the task, at most 5, under its choices and above "Tasks", where the Codex app's New tab lists the chat's recent work; one picked opens in a new browser tab, as the launcher's Browser opens one. **Setting:** Settings › Browser "Suggest pages on new tabs" (`BrowserPageSuggestionPreference`, on by default). Off, a task keeps no pages and nothing is offered (a blank tab shows only the empty state), and each task's kept pages go the next time its snapshot is saved; the address field's history and its suggestions are not affected. Removing the feature leaves those snapshot entries until each task is saved again |
| External app addresses | Follows Chrome 154's rules (`ExternalProtocolHandler`). The host cancels such a navigation and sends `externalApp(tab:request:)` (the address, the origin of the requesting document, the user gesture, and whether that origin has "always allow"), and Yardlet decides (`BrowserHostClient.handleExternalApp`, `BrowserExternalAppPolicy`). (1) Once a page has made a request, further requests from it do nothing until the next click or key press (by the person or the agent) (Chrome's flood protection `g_accept_requests`). (2) If no app opens the address, or that app is Yardlet itself, nothing happens (Chrome only logs it to the console). (3) `mailto:` opens in the default mail app without asking (Chrome: "every platform provides a default handler for it"). Origins and address kinds the person set to "always allow" do not ask either. (4) Otherwise, when the panel shows that tab, a bar above the page asks: "Open ‹app›?", "‹origin› wants to open this application.", Cancel and "Open ‹app›" (Chrome's wording; the app name comes from LaunchServices `urlForApplication(toOpen:)`). If the origin is secure (https, loopback http on this Mac; Chrome `MayRememberAllowDecisionsForThisOrigin`), there is an "Always allow ‹site› to open links of this type in the associated app" box, and when the person checks it, the host writes Chrome's own setting `protocol_handler.allowed_origin_protocol_pairs` (`{origin: {scheme: true}}`) to the tab's profile (`allowExternalApp`). (5) A request that came from the agent's input asks even in case (3): if the tab's last input was an agent tool call (`BrowserTab.isDrivenByAgent`; the person's input is a click or key press on the page in the panel, or the address, back, forward or reload), only the person opens it, from the bar. The agent tools add that fact to their result. (6) So does one that came from a remote device's input, or from a tab a page that input drove opened, until someone here uses that tab (`BrowserTab.isDrivenByRemote`, docs/REMOTE_PROTOCOL.md §15.25); the agent's use of the tab since, a read included, does not end it: another app opens on this Mac only when someone here chooses it. A tab the agent opened, or the agent's input in another tab opened (as a pop-up or as a blocked pop-up opened as a tab), asks the same way until someone here uses it (`BrowserTab.openedByAgent`). While a remote device drove the tab last, the host refuses its downloads, and those of a pop-up its page opens, before they begin (`refuseDownloads`, sent before that input goes; CEF cancels a download given no path, Alloy style, and the bridge keeps no callback for it), until someone here uses the tab or the agent acts on it (`noteAgentInput`: a click, typing, a navigation, not a read; an act that fails before it reaches the page is taken back with `undoAgentInput`), whose downloads are its own. The panel says so (`remoteDownloadStopped`), and an empty tab the page opened for that download closes, as one whose download ended does. Likewise what the page copies because of a remote device's input (its ⌘C and ⌘X, or a Copy button it clicked) goes to that device's clipboard and not to this Mac's (`RemoteTabCopies`, `tabCopied` in docs/REMOTE_PROTOCOL.md §15.25). An app address opened as a new window (a `target=_blank` mail link) does not create a tab (Chrome closes that tab). The bar goes away when the page changes to a new document (like Chrome's tab-modal windows). Yardlet does the opening with `NSWorkspace.open`; QA runs (`YARDLET_QA_BACKGROUND`) do not open anything. host.log has `external app tab=… scheme=… remembered=…` (the address is not logged) |
| Default browser | Yardlet can be chosen as the Mac's default web browser (System Settings > Desktop & Dock > Default web browser). Yardlet never asks to be chosen, and nothing changes until the person chooses it. **What macOS needs:** Launch Services counts an app as a web browser (`LSApplicationRecord.isWebBrowser`, which that setting lists) only when it claims both `http` and `https` (`CFBundleURLTypes`) and views `public.html` (`CFBundleDocumentTypes`); `LSHandlerRank` `Alternate` is enough. Apple's criteria for the passkey entitlement (`com.apple.developer.web-browser.public-key-credential`) name only the two schemes in `Info.plist`. `Packaging/Info.plist` claims http and https and views HTML and XHTML as an `Alternate` handler, so Yardlet does not become the default for HTML files by itself. Only Yardlet.app claims them; the browser host and the helpers do not, so they never show as browsers. **Where a link opens:** the app delegate takes `application(_:open:)`, and the main window's content has `handlesExternalEvents(preferring: ["*"], allowing: ["*"])` so that an open window takes the link: without it SwiftUI opens a new window for each link, and with the scene's `handlesExternalEvents(matching: [])` instead, a link or file that launches Yardlet gets no window at all. `AppModel.openExternalLinks` opens each link or HTML file in a new tab of the side panel of the task the window shows (its focused pane in a split view), shown, with the panel open, as a link in the conversation opens; on the new-task screen, in that screen's panel, whose tabs the task it starts takes over. The window keeps showing the task. A task with no room for another tab (9), or an empty split pane, which has no side panel, sends the link to the new-task screen in the window's tab for it, as ⌘T opens it; with no room there either, to another browser. Links that come while launch reads the task index wait for it. Bringing Yardlet in front is Launch Services' part, which does it unless the opening app asked otherwise; Yardlet only takes a minimized main window out of the Dock or opens a closed one again, as Chrome shows the window it opens a link in, and leaves a window already showing as it is. As Chrome opens an outside link in a new tab of the window used last, Yardlet opens it where its conversation links already open, so the page shows beside the task without taking the window. A tab opened there is that task's tab, which its agent can use too, as with any tab the person opens. **Never back to Yardlet:** "Open in External Browser", the conversation link menu's "Open in default browser" and the last step above go through `OutsideBrowser`: the Mac's default browser, or Safari when that is Yardlet (any copy with Yardlet's identifier, since a development build shares it), so the address does not come back. A task's own fallback when it has no room (a conversation link, a task's server) still asks the default browser; when that is Yardlet, the link takes the steps above. QA: `--ui-fixture-browser-check-only=external-links` (section 11) |
| Downloads | Saved without asking to the user's `~/Downloads` under the suggested name; if the name is taken, `name (1).ext`. The host has `LSFileQuarantineEnabled`, so downloaded files get the quarantine attribute. If the panel is open, when a download finishes the Dock's Downloads stack bounces, a notification appears if notifications are allowed, and "Show in Finder" appears at the bottom of the panel (without a panel the file is only saved). From the second automatic download on the same page (several files from one click, file saves a script made), Yardlet asks for the "Download multiple files" permission as Chrome does (see "Permission requests" below). When a tab a page opened as a new window (a file address opened with `target=_blank`) ends in a download without ever showing a page, Yardlet closes that empty tab and brings the opening tab to the front, as Chrome does (`.download` in `BrowserHostClient`; the opening tab is known from `openedTab`). It closes the tab after the download finishes. CEF stops reporting a download whose tab has closed, so closing early would leave the panel's download line without an end. A download the agent's act started from a web site asks the person once per site for the task, while it goes on; declined, it is cancelled, or moved to the Trash if it already finished (`BrowserHostClient.onDownload`, [AGENT_BROWSER_TOOLS](AGENT_BROWSER_TOOLS.md) section 6, "Where the browser goes") |
| JS dialogs | alert/confirm/prompt/beforeunload belong to their tab, as Chrome's tab-modal dialogs do. The tab holds the dialog (`BrowserTab.javaScriptDialog`, until it is answered, its page goes or its renderer ends), and the panel that shows the tab draws it over the page (`BrowserJavaScriptDialogView`). The title includes the host name of the requesting page, so a page cannot pose as Yardlet. Only that page is blocked: the conversation, the sidebar and the other tasks stay usable. When the panel goes to another tab or task the dialog hides, and it shows again when the panel shows the tab; it is never cancelled and has no time limit (Chrome's alert also waits until it is answered). The dialog takes the keyboard only when the page had it as the dialog came (Return accepts, Escape cancels), so a dialog the agent's click opened does not take what the person is typing in the composer. Whoever answers first, the panel or the agent (`browser_handle_dialog`), the other learns of it through the client-made `dialogClosed` event. If the panel is closed, Yardlet does not answer (section 6). When the person closes a tab in the panel (✕, ⌘W, the close items in the tab menu), the page is asked first, as in Chrome: a tab open in the engine is closed with `requestClose` (host `close_browser(0)`), and for a page that uses "confirm before leaving", the tab stays in the panel while that question comes and is asked with Chrome's "Leave site?" (Leave and Cancel, the same sheet as the navigation question). With Cancel the tab and page stay; with Leave, once the host has closed it (`closed`), the panel goes to the tab used before it, as with other tabs. CEF closes pages without such a handler at once (`NeedToFireBeforeUnloadOrUnloadEvents`). If a tab that is not visible asks, Yardlet brings it to the front to ask (as Chrome activates that tab to ask, `BrowserTab.closeQuestion`). If within 1 second the page neither asks nor closes (`BrowserHostClient.closeAnswerWait`), the tab is closed at once: Chromium gives a renderer that does not answer 500 ms and then closes, but does not apply that timeout to a tab with DevTools attached (`WebContentsImpl::ShouldIgnoreUnresponsiveRenderer`). Each close waits its own second (`BrowserTab.closeRequests`): after the person stays (Cancel) and closes again, the new close is asked again, and the first close's wait does not end it. The agent closing a tab, archiving or deleting a task, and quitting the app do not ask. For a tab Yardlet closes at once like this, the host answers its beforeunload with "Leave" right away (`BrowserSlot.closing`), and a question that has already reached Yardlet is answered with Leave too (`leaveDialog`). CEF asks the page first even on a forced close (`close_browser(1)`) (`DispatchBeforeUnload` in `AlloyBrowserHostImpl::CloseBrowser`), and that tab has already left the panel and the client, so without these answers a page that uses "confirm before leaving" would leave its browser and renderer behind, invisible, until the host ended. It closes within 1 second (host.log `browser closed tab=…`) |
| File choosers | The chooser waits in its tab (`BrowserTab.fileDialog`) until the panel or the agent (`browser_file_upload`) answers it, the page moves to another document (the request was that document's, so the host gets a cancel), its renderer ends or the tab closes. There is no time limit (Chrome's chooser also waits until the person answers). For a tab Yardlet closes, the chooser is cancelled first so the host lets go of its callback and its pending slot (the host has 32). A chooser the person's input opened (a click or key in the panel) opens as the system's `NSOpenPanel`/`NSSavePanel` while the panel shows the tab: not a sheet but a child window of the panel's window, which moves with the window without blocking it, placed at the top center of the page (`BrowserFileChooserPanel`). When the tab stops showing, it closes unanswered; when the tab shows again, it opens again. A chooser the agent's input opened does not open the system's window: it waits in a bar above the page ("The page asks for a file", Cancel and Choose File…), for the agent to answer or the person to open. The system's window takes the keyboard as soon as it opens, so the agent's click would take what the person was typing. The page's `accept` extensions are passed as the allowed types. `multiple`, `webkitdirectory`, `showOpenFilePicker` and `showSaveFilePicker` arrive in their own modes (QA `compat`). `showDirectoryPicker` arrives as opening a file (section 10) |
| Permission requests | When a page requests something Chrome asks about with a permission bubble (notifications, location, clipboard read, downloading multiple files, cookies of other sites, local network, fonts, window management and so on), CEF calls `on_show_permission_prompt`. In the Alloy style without a handler, CEF does not answer (`CEF_PERMISSION_RESULT_IGNORE`), and the page's request would never finish. So the host passes it on as `permissionPrompt` (the site and Chromium's permission names), and when the panel shows that tab, a bar above the page asks ("‹site› wants to: Show notifications", Block, Allow and Close). The answer goes back as `permissionResult` (allow, block or dismiss), and Chromium remembers allow and block per site (as Chrome does; it does not ask on the next visit). A device watching the tab from elsewhere shows the same bar, naming this Mac, and its answer goes the same way, for that very request only (`answerTabPermission`, [REMOTE_PROTOCOL](REMOTE_PROTOCOL.md) section 15.25). When the page goes elsewhere or the tab closes, CEF calls `on_dismiss_permission_prompt` and the bar goes away. While the panel is not showing that tab, the request waits (Chrome also asks when that tab comes to the front). Nothing else waits with it: Chromium shows no window for the request, so the page takes clicks, typing, reading and navigation from the person and the agent (QA `compat`). The agent of the task that owns the tab can close the request (`browser_handle_dialog` with accept false, [AGENT_BROWSER_TOOLS](AGENT_BROWSER_TOOLS.md)): Yardlet answers dismiss, as the bar's ✕ does, so the page's request ends refused (`Notification.requestPermission()` resolves `default`, a location request fails with `PERMISSION_DENIED`) and nothing is allowed. Only the person allows, from the bar here or on a device watching the tab. The agent does not block, because a block stays with the site: tasks share the default profile ("Profiles" above), and Yardlet has no page information or site settings where the person could see or undo a site's answer for notifications or location, so one agent's block would stop the site from asking the person in every task. A close is not kept as an answer, but Chromium counts closes as Chrome does (`PermissionDecisionAutoBlocker`): after three in a row on one site, the fourth request is refused at once without a bar, as after the person's three ✕. By Chromium's defaults that lasts 7 days. Camera and microphone (`getUserMedia`) ask through this bar too ("Use your camera", "Use your microphone"). CEF's `on_request_media_access_permission` denies at once by default in the Alloy style, so the host asks Yardlet with its own prompt number (2^62 or higher) and records the answer in Chrome's own site settings (`CEF_CONTENT_SETTING_TYPE_MEDIASTREAM_CAMERA` and `_MIC`, in that tab's profile) so it does not ask next time (block denies at once, allow allows at once). In a tab the agent drives (`BrowserTab.isDrivenByAgent`, which Yardlet tells the host with `drivenByAgent` before the input that changed it goes; a pop-up starts as its opener was) a site allowed before is asked again, and an allow given there is for that request only, since tasks share the default profile ([BROWSER_SESSION_ISOLATION](BROWSER_SESSION_ISOLATION.md) section 3). When allowed, Chromium opens the device, and at that point macOS asks once, the first time, about Yardlet's access to the camera and microphone (the usage descriptions in the app's Info.plist; the host has the same keys and entitlements). Chromium does not ask macOS before the site is allowed (content `MediaStreamManager`, CEF `media_access_query.cc` source). When the page changes to a new document, the tab closes or the renderer ends, the request is released and ends as denied. Screen sharing (`getDisplayMedia`) is denied, because Chrome's screen and window picker does not exist for a windowless tab |
| PDF | Chromium's PDF viewer (`index.html` of the built-in extension `mhjfbmdgcfjbbpaeojofohoefgiehjai`) opens in a frame inside the PDF page, and the tab title becomes the file name. The URL policy lets only subframes going to that extension pass (`is_pdf_viewer_frame`); a tab or the address field going to that address is blocked. The viewer's download button leads to a download, and its print button to "Printing" below |
| Video and audio codecs | Yardlet builds CEF as Chrome and Electron build Chromium, with `proprietary_codecs=true` and `ffmpeg_branding="Chrome"`, which add the H.264 and AAC decoders of Chromium's FFmpeg (`scripts/build-cef.sh`, section 7), so MP4 files from phones and screen recordings and H.264 streamed through Media Source Extensions play. CEF's own downloads are built without them and play only VP8, VP9, AV1, Opus, Vorbis, FLAC and MP3. Decoding through macOS instead (VideoToolbox, AudioToolbox) would be a patch to carry through every CEF update. The patent notice for the two codecs is in `THIRD_PARTY_NOTICES.md`. QA: `--ui-fixture-browser-check-only=media` (section 11) |
| Certificate errors | Chromium shows its own warning page in the tab ("Privacy error", Advanced → Proceed to ‹host› (unsafe)). The panel does not lay its error card over certificate errors (`net::IsCertificateError`: -200 to -219, and -150), so the card does not hide the warning page and its buttons (QA `compat`: a self-signed certificate, Advanced → Proceed). For errors Chromium does not let the user skip (HSTS sites and so on), the warning page has no such button. On a page opened in spite of its certificate the password manager does nothing ([BROWSER_VAULT_DESIGN](BROWSER_VAULT_DESIGN.md) section 6.2) |
| HTTP authentication | Chromium's own sign-in window (Views `LoginView`: user name, password, Cancel and Sign in) shows as a separate window of the host, like the passkey dialog. As in Chrome it is a web-modal dialog of the tab (`LoginHandler`), so it follows the `ChromiumWindows` rules unchanged (the tab's window, over the panel showing that tab, handing over activation, closing by that task's agent; see "Chromium's windows and tabs" below). When the window appears, the tab's document has already changed to Chromium's empty error page (`chrome-error://chromewebdata/`). The host reports a kind for each window (`kinds` in `chromiumWindow`: among Views windows, signIn if the title is Chromium's own "Sign in" or the Korean for "Sign in" (`IDS_LOGIN_DIALOG_TITLE`, in the host's two locales), passkey for other Views windows, print for AppKit modal windows). The agent tools call this window "Chromium's sign-in window for the site's HTTP authentication" and say that closing it cancels the sign-in |
| Printing | ⌘P (the panel's `print` command, CEF's `Print`), `window.print()` and printing from the PDF viewer take the path where Chromium opens the macOS print window (`NSPrintPanel runModalWithPrintInfo:` in `PrintingContextMac::AskUserForSettings`) as a separate window of the host. CEF does not use print preview for windowless tabs (`CefBrowserPlatformDelegate::IsPrintPreviewSupported`). The modal loop runs inside a Core Animation transaction's completion block, which AppKit runs as a block of the host's main dispatch queue, so that queue runs nothing else while the dialog is open; the host's commands, timers and shutdown go through the main run loop instead (`MainRunLoop`, section 2), which keeps serving its common modes in the dialog's `NSModalPanelRunLoopMode`. Given to that queue, Yardlet's commands that place and close the dialog would wait behind it, which would leave it past the screens, transparent, with the browser, closing the panel and quitting waiting on it. While the dialog is open the host takes every command as usual, as Chromium runs its own tasks in that loop too; a tab closed meanwhile closes, and the dialog stays until it is cancelled. `closeChromiumWindows` cancels it with Escape, and ends the modal session as Cancel would (`abortModal`) should it still be open half a second later. Shutdown ends the modal session first and closes the browsers once it has returned, since quitting the message loop inside it would end the dialog's loop rather than the host's. QA `--ui-fixture-browser-check-only=print` (also a step of `compat`) opens the dialog with ⌘P in the background QA (where it waits past the screens), checks that the host answers a command and is told the dialog's place while it is open, that `closeChromiumWindows` closes it and that the tab's page then answers and loads, and then opens it again and closes the tab and quits with the dialog open (run-check.sh's crash reports and leftover processes, and the host's exit in host.log). The agent tools call this window "the system's print dialog" (the host reports AppKit modal windows as print). This window is not a dialog of the tab but an app-modal window without a parent, so it does not hide with the tab, and which tab it belongs to cannot be known. So no task's agent can close it, and the tools mention it only when they fail, with "which tab opened it is not known, so it may be another task's". For a device watching a task's tab remotely, Yardlet takes the dialog for the tab whose input (the person's on the Mac or on a device, or the agent's) came last, at most 5 seconds before the dialog appeared (`BrowserHostClient.printTab`), and lists it there as `waiting` `print`; the device that gave that input may cancel it, which sends `closeChromiumWindows` for the windows of no tab while no other such window is up ([REMOTE_PROTOCOL](REMOTE_PROTOCOL.md) section 15.25, "A print dialog"). The agent tools and the Mac's own waits leave it as above. On Windows the print window is WebView2's preview, which belongs to its page and is told with its tab ([WINDOWS_BROWSER_HOST](design/WINDOWS_BROWSER_HOST.md), "Events"): the tab is known without that guess, the device that opened it cancels that window alone, and the agent tools treat it as they do a sign-in window of their tab: the call that opened it ends at once and says so, later clicks and keys are not sent, and `browser_handle_dialog` with accept false closes it unless the person opened it. Yardlet leaves this window where it is and raises it just above Yardlet's frontmost window. Whether the print window blocks input to other tabs is not checked (the host's input comes as Yardlet's commands rather than window events, so it is not expected to block it) |
| Chromium's windows and tabs | **Which tab a window belongs to:** the passkey dialog and the sign-in window are web-modal dialogs of their tab, as in Chrome. But in a windowless tab on macOS the parent is empty (CEF 154's `AlloyWebContentsDialogHelper::GetHostView` is empty for a windowless tab, the Aura-only `GetAcceleratedWidget` is `NOTIMPLEMENTED` on Mac, and `parent_view` is not used even when given), and there is no CEF callback that names the tab when the window appears (the dialog's size comes from the stored `GetContainerBounds`). The link that remains is Chromium's rule: when the tab is hidden, the dialog hides within the same call, and when the tab is shown, it appears again (`WebContentsModalDialogManager::OnVisibilityChanged`; CEF `WasHidden` calls `WebContents::WasHidden` directly on the host's main thread, which is the UI thread). So for each `visibility` command from Yardlet, the host (`ChromiumWindows`) compares the windows before and after and records the windows that disappeared or appeared in between as that tab's. When a new window appears while there are tabs that are not hidden, it belongs to that tab if there is only one; if there are several, the host hides each tab for one call and shows it again at once, and assigns the window to the tab whose hiding makes it disappear (those pages see `visibilitychange` twice, very briefly). If it still cannot tell, the tab is -1. The print window has no tab (see "Printing" above). `chromiumWindow` carries `ids` (window numbers) and `tabs` (the tab, -1 if unknown) for each window (QA "Chromium's windows belong to their tab" in `compat`). **Who hears about it and closes it:** the agent tools add only the windows of their own task's tabs to results (the tab id, "Chromium ignores input to that tab until it closes", that the person sees it only when that task's panel shows that tab, and that `browser_handoff` shows that tab to the person), and close only those windows (`closeChromiumWindows(tabs:)`). Other tasks' windows appear neither in results nor in closing. A window whose tab is unknown cannot be closed by any agent. While such a window is open, Chromium drops input to that tab (the person's clicks do not reach the page either). So the agent's click, typing, key and scroll tools send nothing to that tab and answer with a failure: `The click was not sent to tabId "3".` followed by the window's name and kind, that it closes with `browser_handle_dialog` (accept false), and that `browser_handoff` shows that tab to the person. Reading tools (snapshot, screenshot, evaluate) and navigation still work. Other tabs and other tasks' tabs take clicks, typing and navigation, and the person's panel takes clicks too. **When its tab closes:** the host closes the tab's windows itself in the browser's BeforeClose callback (`ChromiumWindows.closed`). Chromium closes them only later (after the close animation, or on the next turn of the run loop), and their teardown stops observing the tab's dialog host, which CEF frees as soon as that callback returns: CEF 154's `AlloyWebContentsDialogHelper` never calls `OnHostDestroying` on its observers as Chrome's browser window does, so the late teardown read freed memory and the host crashed (QA "a tab closed with its sign-in window open" in `compat`). **Where it shows:** Chrome draws a tab's dialog over that tab. Yardlet (`ChromiumWindowPresenter`) finds, for each window, the on-screen panel showing that tab and gives the window a place with `presentChromiumWindows`: centered at the top edge of that panel's page (within that screen), and just above that panel's window (`order(.above, relativeTo:)`, which works with another process's window number too). A window whose tab is unknown stays where it is and is raised just above Yardlet's frontmost window. A window not placed (no panel shows its tab: the agent's background tab, or the person is in another task) waits off screen, transparent, and appears over the panel when the panel shows that tab. When a window appears over a tab of a task whose panel is not on screen, Yardlet opens that task's side panel at that tab, as `browser_handoff` does. It does not change the task the person is looking at, and if that task's panel is showing another tab on screen, it leaves it as it is. This takes the same path as every other wait: a mark on the panel tab, "Waiting in the browser" on the task's row and one notification ("Tabs that wait on the person" below, `AppModel.refreshBrowserWaits`). Windows are placed again when the windows change, when a panel starts or stops showing a tab, when a panel comes on or goes off screen, when Yardlet comes to the front, when a Yardlet window becomes key or main, moves or is resized, and when a Yardlet window is clicked (an `NSEvent` local monitor, after AppKit has brought that window forward). Each time, the window is raised just above that panel's window, so even after a click on a Yardlet window it comes back to the front. The always-on-top level (floating) is not used, so when the person goes to another app, that app's windows come on top. The host's one-second timer does not raise windows (if it did, they would come back over other apps). QA does not actually click a Yardlet window (that would take the person's screen); it sends that window to the front and then calls the click-handling path (`yardletWasClicked`), and checks in the window server's front-to-back order (`CGWindowListCopyWindowInfo`) that the Yardlet window came to the front and then the sign-in window came in front again |
| Tabs that wait on the person | What a tab waits on from the person is one value, `BrowserHostClient.personWait(of:)`, the most pressing first: the agent's handoff still waiting for an answer (`browser_handoff`) > one of Chromium's windows over the tab (passkey, sign-in) > a permission request > another app to open > a JS dialog > a file chooser. The tab holds every one of these windows and bars, and they show over a panel only while that panel shows the tab (each row above). While a tab waits: (1) the tab in the panel's tab strip gets an orange dot (only a tab not shown; its help and accessibility name say what it waits for, such as "‹site› asks for a passkey"); (2) the task's sidebar row ends with an orange globe, "Waiting in the browser" (`SidebarTaskStatus.waitingInBrowser`, ranked after a question). It is `TaskAttentionDetail.browserWait`, so the Dock badge, ⌥⌘A, the activity list and the menu bar count it too; (3) one macOS notification goes out ("Waiting for you in the browser", body "‹task title›: ‹site› …"). No notification is sent when the tab shows in a panel on screen and Yardlet is in front, nor for a handoff, which has its own; it is withdrawn when the wait ends. Clicking it opens the task with its panel on that tab (`SystemNotificationTarget.browserTab`). For a task whose panel is not on screen, the panel is left on that tab when the wait begins, so the person finds the window when they go to the task. Yardlet never moves the person's screen to that task, which would take the screen while the person types or reads in another task (the Codex app likewise goes to the conversation and tab only when the person clicks its notification). A JS dialog or file chooser that the agent's input opened, and a permission request the page made while the agent drove the tab (`BrowserTab.permissionByAgent`; the agent can only close it), can be answered by the agent, so it does not count as a wait while that task's turn runs (`BrowserPersonWait.agentLed`; the panel tab is still marked). If it is still open when the turn ends, it waits like the others from then on. The agent's results still report only their own task's tabs |
| The tab the person uses | While the person uses one of a task's tabs, the agent uses another without taking the screen. `BrowserHostClient.personUse(of:)` says whether the person is using a tab: a panel on screen shows it or a remote device watches it, and its page has the person's keyboard in that panel (the panel's view is the first responder of the key window, `setPanelKeyboard`) or the person's last click, key, scroll, drag, input-method text, address, Back, Forward or Reload, in the panel or from the device, came within 30 seconds (`personUseWindow`); a device that only watches does not count. 30 seconds covers a pause while reading before the next scroll. Meanwhile the agent's `browser_tab_select` and `browser_tab_new(foreground)`, and a new window that the agent's tab opens in front, do not change the tab the panel shows. That tab becomes the agent's active tab (`agentFronts`, `agentTab(forSession:)`), which tools without a `tabId` use. When the person shows another tab in the panel, an agent that worked in the front tab during its turn keeps that tab as its active tab, so its calls without a `tabId` do not move to the tab the person just showed. When the panel shows the agent's tab, the two are one again; when the turn ends (`endAgentTurn`), the agent's active tab goes, and the next turn's first call without a `tabId` uses the panel's tab again. The panel's tab strip puts a sparkles mark ("The agent is using this tab") on the tab the agent used last in its turn (`agentUsedTab`) when that tab is not the one shown. When the agent uses a tool on the tab the person is using, nothing is refused: the result ends with that fact and with `browser_tab_new` and `browser_handoff` ([AGENT_BROWSER_TOOLS](AGENT_BROWSER_TOOLS.md) section 2, "The tab the person uses"). When the person is not using the panel, it follows the agent |
| The tab the agent holds | A panel does not take a tab from the agent because the person focuses or watches it. The agent holds a tab (`BrowserHostClient.isHeldByAgent`, kept as `BrowserTab.isAgentHolding` and told to the panel through `onHoldChange`) while its turn that used the tab is still going, its last activity there came after the person's last input, the person has not used the page within `personUseWindow`, and the tab waits on nothing from the person (`personWait`: a handoff, a Chromium window, a permission, another app, a JavaScript dialog or a file chooser lifts the hold while it waits). A held tab is not the person's (`personUse(of:)` is nil, its page's keyboard or not). Its panel drops the person's pointer, wheel, keys, input-method text, drags, edits other than Copy and context-menu choices before they reach the page (`BrowserHostPaneController.isPageInput`); a press still makes the view first responder and focuses its pane, and the tab strip, address field, toolbar and shortcuts work as before. Over the page lie an accent aura inside its edges (a wide soft glow and a tighter one under a 2.5 pt accent edge) and, at the bottom centre, a pill "The agent is using this tab" with Take control and an accent ring (`BrowserAgentHoldOverlay`); a narrow panel drops the words. A lighter band travels around the edge every eight seconds and the glow breathes slowly; under Reduce Motion both stay still at full strength and the overlay fades in without motion. A press or key the hold kept out brings the glow to full strength, widens the edge and lifts the pill for a moment. Take control (`BrowserTab.takeControl`) counts as the person's input: the hold lifts, the page takes the keyboard, and the agent's tools say the person is using the tab. A person who took control, or gave the page input since the agent last held it, keeps it while its page has their keyboard, however long they read; the agent holds it again once they have left the page (no keyboard, no input within `personUseWindow`) and the agent acts on it, or at its next turn. A person who only watched gets no such keeping: when a wait ends, the hold is back. The end of a turn lets every tab of the task go at once (`endAgentTurn`), before the agent's emulation is undone. While held, a key press goes neither to the input method nor to the page, a modifier held for a shortcut does not count as a kept press, and the page refuses drops. A remote device watching the tab hears of the hold in its list and keeps its own input out the same way, with Take control of its own; a phone's size waits until the hold lifts (`BrowserTab.sizeForRemote`; [REMOTE_PROTOCOL](REMOTE_PROTOCOL.md) section 15.25, "The tab the agent holds") |
| Payment API (wallet buttons) | The browser process starts with `--disable-features=WebPayments` (in the same place as `NativeNotifications`, which turns off notifications, `disable_features`). Chromium sets `WebPreferences.payment_request_enabled` from that feature (`WebContentsImpl`), and Blink turns `PaymentRequest` on from that value, so pages have no `PaymentRequest`. Then payment pages that choose wallet buttons such as Google Pay and Apple Pay through that API do not show the buttons, and the person pays by entering a card. With the API on, the buttons would show but `show()` would always end with `AbortError`, because a windowless tab has no Chrome window |
| The agent's cursor | While the agent acts on the tab a panel shows, the panel draws where and what: a pointer that moves to the point of a click or scroll, a ripple at a click, and a short label ("Clicking…", "Typing…", "Scrolling…", "Opening a page…", "Choosing an option…", "Pressing a key…", "Choosing a file…", "Filling in…") beside it, or at the top of the panel before the agent has pointed anywhere. The tools send a cue (`BrowserAgentCue`) through `BrowserAgentPage.showsCue` and `BrowserTab.onAgentCue` to the panel's `BrowserHostView`, which draws it in `BrowserAgentCursorOverlay`: Core Animation layers above the page's layer, made on the first cue. Nothing goes to the page or to Chromium, so the page's layout and events, `browser_screenshot` and `browser_snapshot` never see it. It fades out 1.6 seconds after the last cue, at once when the person moves the mouse, clicks, scrolls or types in the panel, and when the agent's turn ends or the person takes control; then its layers are hidden and run no animation. With Reduce Motion the pointer jumps instead of moving and the ripple only fades. A CSS point becomes a panel point through the page's zoom and the emulated screen's frame (`viewRect`) |

## 4. Input

- Mouse (click, drag, move, exit), wheel and trackpad (precise deltas and momentum phases carry straight through to page
  scrolling), pinch zoom.
- The mouse's back and forward buttons (buttons 4 and 5) go back and forward in the tab's history when released over the
  page, as the Codex app's browser page sends them, and do not reach the page: Chromium's off-screen mouse input knows
  only left, middle and right. Over the page they are the page's, so the window's Back and Forward do not run; anywhere
  else in the window they are the window's (`MouseNavigationMonitor`, `MouseHistoryNavigating`).
- Keys: a full table from macOS virtual key codes to Windows key codes (`BrowserKeyCodes`, based on Chromium's
  `keyboard_code_conversion_mac.mm`): letters, digits and symbols, arrow keys, Home/End/PageUp/PageDown, Delete, F1 to
  F20, keypad, modifier keys (Shift/Control/Option/Command/ Caps Lock, left and right told apart), the Korean/English
  key (`kVK_JIS_Kana` → VKEY_HANGUL). Modifier keys send press and release through flagsChanged.
- Input methods such as Korean: the panel view is an `NSTextInputClient`. Text being composed goes as `composition.set`
  (with underlines), committed text as `commit`, and the end of composition as `finish`; keys the input method used show
  in the DOM as `Process` (229). When the input method commits text and passes the key on (`doCommandBySelector:`,
  Return, arrow keys or Tab after Korean composition), the key itself is sent after the committed text (as
  in Chrome's `render_widget_host_view_cocoa.mm`), so the first Return after composition reaches the page.
  A mouse press while the input method composes, and the keyboard leaving the page (the address field, the composer),
  keep the shown text where it was typed, as Chrome does (`finishComposingText` on a press; Blink keeps the text when
  the page loses focus): the view asks the input method to discard its composition (`discardMarkedText`) and, unless
  the input method commits the text itself, sends `finish` before the press or `focus` false. A press
  that moves the page's focus to another field leaves the view first responder, so without this the input method would
  go on composing the same word in the new field; and a page that has lost focus takes no text the input method commits
  afterwards, so `cancel` there would lose the word.
  The candidate window's position uses the character bounds the host reports.
- Password fields: while a password field on the page (`<input type=password>`, in any frame) has the
  keyboard, that is, while the focused field of the visible tab is a password field and the panel view is first
  responder of the key window, Yardlet turns on secure input (`EnableSecureEventInput`) as Safari does and allows only
  Roman input sources in the panel view's input context
  (`allowedInputSourceLocales = [NSAllRomanInputSourcesLocaleIdentifier]`, WebKit
  `WebViewImpl::updateSecureInputState`). Entering a password field with a Korean input source switches the input source
  to a Roman one, and other processes cannot snoop on the keys. Both are turned off on another field, when the panel loses the
  keyboard, on another tab, when the panel closes (the view leaves the window), on another window, sheet or app (the
  window's key state), on renderer exit and on host exit (the tab detaches from the view), and they are turned off as
  many times as they were turned on (`BrowserHostView.updateSecureInput`, `BrowserSecureInput`). AppKit takes first
  responder away from a hidden view, so they turn off with it. The input source limit applies only to that view's input
  context, so it does not linger in the conversation composer or other apps, and the system withdraws secure input when
  the process ends. Chrome does the same with `ui::ScopedPasswordInputEnabler` (secure input, and only ASCII input
  sources through `TSMSetDocumentProperty`) and also turns off the input method in password fields by returning nil for
  `inputContext`. Yardlet does not turn off the input method (section 10). The renderer reports the field's kind. CEF
  154's windowless view does not give the browser process the kind of the focused field (`on_virtual_keyboard_requested`
  gives only `inputmode`, and only when the input method is brought up). So the Helper's renderer handler
  (`YardletCEFHelper/FocusedField.c`) sends a process message whenever a frame's focus changes
  (`on_focused_node_changed`, the standard CEF path cefclient uses for editable-field notices), saying what the newly
  focused element takes: no text (buttons, checkboxes, selects, date pickers, disabled or read-only fields), a password
  (`<input type=password>`, whatever its `inputmode`), or text and the keyboard it asks for by its type or `inputmode`
  (`email`, `url`, `tel`, `numeric`, `decimal`, `search`; `contenteditable` is text). The host emits a `passwordField`
  event for each tab only when its password state changes, and an `editableField` event (`kind`, and `focusMoved` when
  focus went into a text field) when the kind changes or focus moves into a text field, which a remote device uses
  to raise its keyboard (docs/REMOTE_PROTOCOL.md, "15.25 A task's browser tabs"). When a new document comes into the
  main frame (or the frame that had the focused field), the host turns the state off and asks that renderer for the
  field focused now. Only the frame that holds the focused field clears it: focus that moves into another frame's field
  can be told before the old frame's blur. A removed iframe that held the focused field clears it as it detaches. This is because a page restored from the back-forward
  cache comes back with focus in a field and reports no focus change. Reports from frames a new document replaced
  (`is_valid` false) are dropped, and the state turns off when the renderer ends. The tab holds the last value and uses
  it when the panel shows it again.
- Keyboard focus: when the panel view is the window's first responder, the visible tab's page has focus (`focus`). When
  the same view shows another tab (between browser tabs, a reopened tab, a replaced tab), the tab that was shown loses
  focus and the new tab gets it, as in Chrome.
- Focus stays when the page changes: navigation to a new document (links, form submission, script
  navigation, back and forward, reload, back-forward cache) and the commit of a cross-site iframe. Chromium hands focus
  to the renderer of a new page view or iframe only if the previous view had focus (`old_view->HasFocus()` in
  `RenderFrameHostManager::CommitPending`), but in CEF 154's windowless view `HasFocus` is always false and `Focus` is
  an empty function (fixed in CEF 156 by `dff7cc2c12`, chromiumembedded/cef#4301). Left alone, the new page would lose focus:
  keys would still go in, but the caret would not be drawn and `document.hasFocus()` would be false, as on a sign-in
  password field on the document after the user name is submitted. The host remembers Yardlet's last `focus` for each tab
  (`BrowserSlot.focused`), and whenever a new document commits in a frame (`on_load_start`), it gives `set_focus(1)`
  again if that value is true. Chromium passes the main widget's focus on to the page's other processes (iframes)
  (`ReplicatePageFocus`), and Blink does nothing if focus is already there. If the panel does not have the keyboard,
  focus is not given. After upgrading CEF to 156 or later, CEF does the same thing, but leaving this in place only gives
  the same value again.
- Navigating from the address field with Enter or the open button gives the page the keyboard (Chrome's
  `BrowserUiController::UpdateUIForNavigationInTab` → `SetInitialFocus`), so an autofocus field has its caret. If the address cannot be opened (URL policy), the
  keyboard stays in the address field.
- Input timestamps: CEF's macOS path reads the timestamp of the key, mouse and wheel events it is handed from
  `[NSApp currentEvent]`, and uses 0 if there is none (`browser_platform_delegate_native_mac.mm`). While it hands over
  input, the host returns an event with the current time (`CLOCK_UPTIME_RAW`) as `currentEvent`
  (`YardletBrowserHostApplication`). Without it key events are stamped seconds late, and when an SPA navigates on
  input stamped earlier than the page opened, Blink's soft navigation CHECK ends the renderer (section 3, "Renderer
  exit").
- Default shortcuts when the panel view has focus (see [Mac keyboard shortcuts](DESIGN_SYSTEM.md#mac-keyboard-shortcuts) to change them): ⌘C/⌘X/⌘V/⌘A/⌘Z/⇧⌘Z, ⌘+/⌘−/⌘0 zoom in and out, ⌘F find, ⌘G and ⇧⌘G the next and previous match
  (opening the find bar again where it is closed), ⌘L address field, ⌘R reload, ⇧⌘R reload ignoring the cache
  (`reload_ignore_cache`), ⌘P the system's print dialog (section 3, "Printing"), ⌘[/⌘] back and forward. Each is read by what its key types with ⌘, as the menu bar reads it, so a Korean or
  other non-Latin input source takes them too. Tabs (only when the window's focus is on the page): ⌘T new panel browser
  tab, ⌘W close this tab (the panel tab closing rule), ⌘⇧T reopen a closed tab as a new tab, ⌃Tab and ⌃⇧Tab next and
  previous browser tab, ⌘5…⌘8 that tab, ⌘9 last tab. ⌘1–⌘4 go to the window's keys (task panels) first. While the
  panel's address field or find bar has the keyboard, ⌘T, ⌘W, ⇧⌘T, ⌘F, ⌘G, ⇧⌘G, ⌘L, ⌘R, ⇧⌘R and ⌘P still act on the
  panel, as Chrome's do from its toolbar (`MacShortcut.browserPanelCommands`); the field keeps its editing keys, and the
  keys that show another tab and zoom go to the window. Elsewhere outside the page (the conversation) the same keys go
  to the window's task tab strip.
- Find bar: Return and ⇧Return (the find bar's Previous result key) go to the next and previous match, and **Aa**
  (Match Case) keeps to the matches of the same case, as Safari's find bar does.
- Link addresses: the address of the link under the pointer shows at the page's lower left, as Chrome's status bubble
  (`on_status_message` → `statusText`), and goes when the pointer leaves the link or the page changes. It takes no
  clicks. An address that carries a value the vault filled shows nothing (the bridge and the panel both check), and
  one longer than 2,048 characters is cut.
- Zoom: while the page is not at 100%, the address field shows its zoom (`110%`), and a click returns it to 100%, as
  Safari's does. The host reports the zoom after each zoom command and whenever loading starts or stops, since Chromium
  keeps a zoom for each site (`zoomLevel`).
- Sound: as in Chrome and Safari, only a tab that has played sound since its document started shows a speaker, on its
  tab and in the panel's header (`BrowserTab.audio`): a speaker while it plays aloud, a crossed speaker once muted.
  Clicking it, or Mute Tab and Unmute Tab in the tab's menu, mutes or unmutes the tab
  (`BrowserTab.setMuted` → `audioMuted` → CEF `set_audio_muted`). A tab that has played no sound shows nothing, muted
  or not, so the pages the agent's muted tabs open show no speaker. The menu follows the tab's mute itself
  (`isMuted`), so a silent muted tab offers Unmute Tab. The host learns
  of sound when Chromium asks the audio handler for stream parameters (`get_audio_parameters`, which returns 0 so no
  audio is captured) and reports it once per document (`audible`). Chromium asks whenever its audio monitor finds the
  page audible, which it measures before the mute, so a muted tab that plays sound reports it too (Chrome's crossed
  speaker rests on the same signal). With no capture there is no callback when sound stops (CEF's
  `on_audio_stream_stopped` follows a capture), so the speaker stays until the next document, a renderer that ends, or
  a release by the memory saver. With "Mute tabs the agent uses" in Settings › Browser (on by default), a tab
  is muted when the agent opens or uses it (`followAgentMute`, on every change of `isDrivenByAgent`): a tab the agent
  opens, a popup it inherits, and a tab the person opened that the agent then navigates or clicks in. Once the person
  mutes or unmutes a tab, the agent's use no longer changes it, and a tab reopened in place, or a popup it opens,
  keeps that choice (the bridge gives a popup its opener's mute before Chromium creates it). Turning
  the setting off unmutes the tabs it muted and leaves the ones the person muted; turning it on mutes the tabs the
  agent drives. The bridge keeps the mute in the tab's slot and applies it when Chromium creates the browser, and the
  app sends it again when a released tab opens again (`restoreBrowserSettings`). A muted tab does not count as playing
  sound for the memory saver: the page signals carry `is_audio_muted`, and neither a document that started audio nor
  a playing media element protects it (`TabDiscarder.refusal`).
- Drag and drop: files from Finder can be dropped on the page (`drag` command → CEF drag target). Dragging out of the
  page is not supported.
- Emulated screen size (section 3, "Screen size emulation"): while the panel draws the page shrunk, the
  positions of mouse, wheel and drag and drop are converted to page coordinates with `pagePoint`, and the places of the
  input method's candidate window, context menus and VoiceOver elements with `viewRect`. Clicks outside the emulated box
  are not sent to the page. `<select>` lists (the popup layer) are inside the page layer, so they shrink with it.
- Cursor shapes, `title` tooltips, `<select>` lists (the popup layer), right-click menus (CEF's menu model as an
  `NSMenu`, its submenus included). The host sends what the menu is on (a link's address, an image's, the selection,
  an editable field), and the panel lays the menu out as Chrome's: on a link Open Link in New Tab (behind) and Copy Link
  Address; on an image Open Image in New Tab, Save Image As… (the download asks where to save it with the file dialog)
  and Copy Image (downloaded through the tab's profile and put on the pasteboard by the host); then the page's own items,
  where its Back, Forward, Reload (which CEF's menu leaves out) and Print show only on the page itself; on selected text
  Search Google for it, in a tab in front; then the vault's items (a strong password on a password field, the site's
  saved sign-ins under Fill Saved Sign-In) and Import from Another Browser…. CEF's View Source is left out, since the
  URL policy refuses `view-source:` pages. Menu titles carry no mnemonic (`복사(&C)` shows as `복사`). A link is offered
  only at an `http` or `https` address and an image also at a `data:` one, and either at a `file:` address only on a
  `file:` page (`BrowserPageMenuAction.mayOpen`); an action whose address or search carries a value the vault filled
  stops with the panel's notice. The host checks Copy Image's and Save Image As…'s address again before it downloads
  (`page_may_pass_on`: the URL policy, `file:` only from a `file:` page, no filled value).

## 5. Accessibility (VoiceOver)

Because rendering is windowless, Chromium does not create macOS accessibility objects (the "TreeOnly" mode in CEF's
documentation). Yardlet receives CEF's accessibility tree and rebuilds it as `NSAccessibilityElement`s. The construction
follows the same approach as cefclient's OSR accessibility (`osr_accessibility_helper`, `osr_accessibility_node`). The
cefclient source is not in the minimal distribution; field names and units follow real CEF output.

**Flow.** For each panel, a `BrowserAccessibilityBridge` attaches to `BrowserHostView.accessibilitySource`.
1. Turning it on sends the `accessibility(tab:isEnabled:)` command. The host calls `set_accessibility_state`.
2. CEF calls `on_accessibility_tree_change` and `on_accessibility_location_change`. CEF does not pass the browser to
   these handlers, so the bridge keeps a separate client, render handler and accessibility handler for each tab to tell
   the tabs apart.
3. The bridge builds JSON with `cef_write_json` (about 80 ms for 10 MB on a large page, on the CEF UI thread).
4. On a separate serial queue, the host keeps only the needed fields with `CEFAccessibilityReducer` and sends them as
   `accessibilityTree` and `accessibilityLocations` events.
5. The engine's `BrowserAccessibilityTree` applies them by Chromium's rules. Nodes are replaced whole, `clear` removes
   descendants, unreachable nodes are removed, and iframe documents are kept as separate trees. An iframe tree that
   arrives before its parent is kept too.
6. The bridge creates elements and posts notifications.

**On only when needed.** It is turned on only when:
- VoiceOver is on.
- An accessibility client has asked for the panel view's children, the element at a point (hit test) or the focused
  element.

It is turned off and the tree dropped when:
- VoiceOver is off and nothing has asked for 60 seconds.
- The panel was closed.

Until it is turned on, the renderer does no accessibility work, and asking again after it was turned off brings the
whole tree again. When another accessibility app (a window manager,
an automation tool and so on) asks about the inside of the panel, it turns on then too.

**Fields kept.**
- Role, name, value, description, placeholder, role description
- States: focusable, editable, expanded/collapsed, hidden, ignored, multiline, protected, required, visited and so on
- checked/selected/disabled, `haspopup`, heading level, table and set positions, range values, text selection, link URL
- Child frame trees, children, location (device pixels relative to the offset container), scrolling

Dropping the inline text boxes made for every line (including their per-character position lists) cuts the size the
most. CEF output has no DOM node numbers.

**Exposure rules (engine).**
- Unwrapped into the parent: unnamed generic containers, paragraphs, labels, forms and rowGroups, and iframe documents.
- Left out: hidden (invisible) subtrees, list markers, line breaks.
- Kept as elements without children: roles whose content is only their name, such as buttons, checkboxes, text inputs
  and selects.
- Text used as the name: links, headings, list items and table cells that hold only text.
- A select's options (`menuListOption`) are not kept as children; the select exposes them separately.

**Roles.**
- Basic roles: button, link, text field and text area (secure and search subroles), checkbox (switch and toggle), radio,
  pop-up button (select), combo box, heading (`AXHeading`, its value is the level), static text, image, list, table, row
  and cell (row count, cell position), slider, progress, tab, menu, toolbar, tree.
- Landmark subroles: banner (`header`), navigation, main, footer (`footer`), complementary, search and region; article,
  alert, dialog.
- Roles AppKit does not describe (headings, landmarks and so on) get their role names directly, in Korean or English.

**Coordinates.**
1. Starting from the node's location, walk up the offset containers, adding their positions and subtracting each
   container's scroll (Chromium's rule). The result is page coordinates in device pixels.
2. Divide by the scale to get view coordinates, then convert through window coordinates to screen coordinates. An iframe
   document continues from that iframe's position.

Chromium does not send ordinary scrolling into the tree. CEF's location changes arrive as an empty list, and the root's
`scrollY` comes again only when the size changes. So the host sends `on_scroll_offset_changed` as a
`scrollOffset(tab:x:y:)` event (view points), and the tree uses this value until the root comes again, so the frames of positioned elements, of elements after
scrolling and of elements inside an iframe match the page's `getBoundingClientRect`.

**Notifications.**

| Notification | When it is posted |
|---|---|
| `layoutChanged` | After a structure change (at most once per 150 ms) |
| `valueChanged` and `titleChanged` | For elements whose value or name changed |
| `focusedUIElementChanged` | When focus changes and the panel view is first responder |
| `uiElementDestroyed` | For elements that went away (when there are 20 or fewer) |

**Actions.**
- AXPress: if the element is off screen, scroll the page, then click the element's center as mouse input to the panel. A
  select opens its options as a native `NSMenu`.
- Setting focus (`AXFocused`), setting a text value (`AXValue`), choosing in a select, `AXScrollToVisible`: the CEF tree
  has no DOM node numbers, so the element is found by position. If needed, the page is scrolled, and then a single
  `Runtime.evaluate` acts on the DOM element at the element's center. A value is set by selecting all and then
  `insertText`, so the page's input events fire. A select sends input and change events.
- Same-origin iframes are followed into. Inside a cross-origin iframe, only AXPress works.

## 6. Agent-side API (engine)

The agent browser tools and the Yardlet MCP server use `MacBrowserHost.shared.client` (`BrowserHostClient`).

| API | Use |
|---|---|
| `openTab(forSession:url:viewport:)` | Gets the task's front tab: that tab if there is one (without reopening the page), otherwise it opens one (starting the host too). Opened without a panel, it uses `BrowserViewport.offscreenDefault` (1280×800, 2x) |
| `tab(forSession:)` | The task's front tab (the tab the panel shows) |
| `agentTab(forSession:)` | The tab agent tools without `tabId` use: the agent's active tab where it has one apart from the front tab, else the front tab (section 3, "The tab the person uses") |
| `tabs(forSession:)` | The task's tabs (in strip order, the same as the order of the panel's browser tabs) |
| `tab(key:forSession:)` | The tab of a panel tab key |
| `newTab(forSession:url:viewport:select:key:after:)` | Opens a tab at the end (or right after `after`). If `select` is false, it stays behind the front tab. `key` is the panel tab it becomes (a new key by default). With 9 tabs, `BrowserTabLimitError`; if a tab with that key already exists, `BrowserTabKeyInUseError` |
| `select(_:)` / `BrowserTab.select()` | Brings the tab to the front |
| `show(_:)` | The panel shows the tab (the person's choice, or the panel following the engine): it comes to the front, and an agent that worked in the front tab during its turn keeps that tab as its active tab |
| `selectForAgent(_:)` | The agent's choice (`browser_tab_select`, a new tab in front): while the person uses another tab in the panel, the panel stays and only the agent's active tab changes; returns the person's tab |
| `personUse(of:)`, `personUsedTab(forSession:)`, `setPanelKeyboard(_:on:)`, `personUseWindow` | Whether the person is using a tab (a panel on screen or a remote watch, the page's keyboard, input within 30 seconds, not held by the agent) |
| `isHeldByAgent(_:)`, `BrowserTab.isAgentHolding`, `onHoldChange`, `takeControl()` | Whether the agent holds a tab, and the person's Take control |
| `personWait(of:)`, `onPersonWaitsChange` | What a tab waits on from the person (a handoff, a Chromium window, a permission, another app, a JS dialog, a file chooser), and when that changes (section 3, "Tabs that wait on the person") |
| `agentUsedTab(forSession:)`, `endAgentTurn(forSession:)` | The tab the agent used last in its turn (the panel tab's mark); the end of the turn (clears the agent's active tab and the mark) |
| `closeTabs(forSession:)` | Closes all of the task's tabs and forgets their addresses (archive or delete) |
| `replace(_:url:)` | Replaces a tab that is not responding with a new tab with the same key, position and front state (not put in the closed-tab list; if a hang callback is held, the renderer is ended first) |
| `waitForPage(_:)` | The Wait action for a tab that is not responding (reports it again if it still does not respond after 15 seconds) |
| `rememberedTabs(forSession:)`, `restoreTabs(forSession:viewport:)`, `rememberTabs(_:forSession:)`, `reopenClosedTab(forSession:viewport:)` | Reopen the tabs lost when the host died or ended (including at app quit), or the tabs saved with the task before an app restart, with their order, front tab and keys (`BrowserRememberedTabs.keys`). Reopen a closed tab with a new key |
| `addTabsObserver(forSession:_:)` / `removeTabsObserver` | Called when a tab opens or closes, the front tab changes, a title, address or icon changes, or loading starts or ends (not for frames or other loading states). Used by the panel and by panel tab sync |
| `popupOpened` and `newWindow` events → `openedTab` event | A page's new window. A window the host created (`popupOpened`) is taken by the client as a task tab; a request the host did not create (`newWindow`) opens a new tab. The opening tab gets `openedTab(tab:newTab:url:)` (`newTab` nil outside a task or with 9 tabs). The agent tools report it in their next result |
| `noteAgentActivity(forSession:)` / `BrowserTab.noteAgentActivity()` | Called whenever the agent uses the browser. Keeps the tab visible to the engine for `agentVisibleWindow` (60 seconds) even without a panel, and shows an "Agent" mark in the panel header for 4 seconds |
| `BrowserTab.devTools` | CDP client (`send(method:params:session:timeout:)`, `nextEvent`, `events`), `attachFrames()` and `frameSessions` (sessions of cross-site frames, section 3) |
| `BrowserTab.emulate(_:)`, `emulateColorScheme(_:)`, `endAgentEmulation()`, `emulation`, `onEmulationChange` | Screen size and color scheme emulation (section 3, "Screen size emulation") |
| `BrowserTab.handOff(reason:)`, `answerHandoff(_:)`, `endHandoff()`, `handoff`, `onHandoffChange` | The handed-over state of `browser_handoff`. The panel bar answers it and the agent's wait reads it |
| `BrowserTab.addEventObserver(_:)` / `removeEventObserver(_:)` | Receives events separately from the panel's `eventHandler` (dialogs, downloads, addresses and so on) |
| `BrowserTab.key`, `unresponsive`, `currentURL`, `lastPageURL`, `title`, `favicon`, `isLoading`, `canGoBack`, `canGoForward`, `session`, `isPanelAttached` | State (the panel reads it when it brings a background tab to the front) |
| `attachPanel(to:)` / `detachPanel(from:)` | Panel only |
| `openTab(url:viewport:)`, `closeTab(_:)`, `BrowserTab.close()` | Tabs without a session (kept until closed) and explicit closing |
| `accessibility(tab:isEnabled:)` command, `accessibilityTree`, `accessibilityLocations` and `scrollOffset` events | Used by the panel's accessibility bridge (section 5). The agent tools can use the CDP `Accessibility` domain separately |

When a page opens a JS dialog or file chooser, its tab holds it (`BrowserTab.javaScriptDialog`, `fileDialog`) until
someone answers with `javaScriptDialogResult`/`fileDialogResult`, the page goes or the tab closes; a dialog pauses the
page's scripts meanwhile. A panel that shows the tab draws the dialog over the page and opens the chooser (section 3).
The agent tools receive the `javaScriptDialog` and `fileDialog` events through `addEventObserver` and can answer them.
Whichever side answers, the tab sends the other the client-made `dialogClosed(tab:dialog:)`, so the panel's dialog goes
and the agent does not take a dialog the person answered as still open.

## 7. Build and signing

- `scripts/build-app.sh` uses a pinned CEF: `154.0.28+g564dd6c+chromium-154.0.8037.58`, macOS arm64 minimal, built with
  Chromium's H.264 and AAC decoders and the release team's keychain groups for Touch ID passkeys by
  `scripts/build-cef.sh` (below). The archive
  `cef_binary_154.0.28+g564dd6c+chromium-154.0.8037.58_macosarm64_yardlet_minimal.tar.bz2` is an asset of this
  repository's `cef-154.0.28-yardlet` release, SHA-256 `e5934e060d50c548e8a19247215f047a6d8cbe15414d61ecc4b7c3e74692fae3`; the framework executable's SHA-256 is
  `5b5913af6eb22b43c1c6ab4f7f7467a1a775fa4a2e7d99c6a4337bc7b122c994`. The script verifies and uses the unpacked distribution in `~/Library/Caches/Yardlet/CEF/`, and if
  only the archive is there, it checks the archive's SHA-256 and unpacks it. If neither is there, it shows the download
  command and stops; `YARDLET_DOWNLOAD_CEF=1` downloads the pinned archive instead. The `_yardlet` in the name keeps it
  apart from CEF's own download of the same version, and from the earlier `_codecs` build, in that folder.
- An Intel bundle (`YARDLET_ARCHS=x86_64`) uses CEF's own macOS x64 minimal distribution of the same version, downloaded
  from CEF's site: `https://cef-builds.spotifycdn.com/cef_binary_154.0.28%2Bg564dd6c%2Bchromium-154.0.8037.58_macosx64_minimal.tar.bz2`,
  138,668,823 bytes, SHA-256 `0a4269342ed049ad571133eae93f90466cae6fea881872a3383c991c2945da11` (its SHA-1 matches the one
  CEF's index publishes); the framework executable's SHA-256 is `94026293641d1dfabccfb33d9cb35cf3bb263f73c7dd8620f8548a2c17843bad`.
  It has no H.264 or AAC decoders, so the browser on Intel Macs plays neither. An x64 build with them would be made as the
  arm64 one is (CEF builds x64 on an Apple silicon Mac with `CEF_ENABLE_AMD64=1` and `--x64-build`); `build-cef.sh` makes
  only the arm64 one so far.
- `scripts/build-cef.sh <work directory> [parallel compiles]` makes that archive. It checks out CEF at the pinned commit
  and Chromium at the version CEF names, with CEF's `automate-git.py` and the options CEF's "Automated Build Setup" gives
  for macOS ARM64 (`--no-chromium-history --with-pgo-profiles`, `GN_DEFINES=is_official_build=true`), then runs the steps
  that tool runs next: CEF's `gclient_hook.py` (CEF's patches and `gn gen`), `autoninja` for `cefclient` and
  `make_distrib.py --minimal`. Its `GN_DEFINES` add `proprietary_codecs=true ffmpeg_branding=Chrome`, `symbol_level=1`
  (line tables only, enough for crash stacks, where an official build defaults to full symbols) and
  `treat_warnings_as_errors=false` (CEF names the macOS 26 SDK for this branch, and a warning from Xcode 27.1's newer
  SDK must not stop a build of hours). The last two change no code. One more,
  `branding_file_path=//chrome/app/theme/yardlet/BRANDING`, points at a copy of Chromium's BRANDING that the script writes
  with `MAC_TEAM_ID` set to the team that signs releases (`YARDLET_CEF_TEAM`) and `MAC_BUNDLE_ID` set so that the
  group ends in `com.zzunkie.webauthn`. Chromium builds its keychain groups from these two, so the Touch ID
  groups come out as `<team>.com.zzunkie.webauthn` and `…-uvk`, which the browser host's profile can grant, with no change to the binary afterwards; the cookie key's keychain service, data
  paths and helper identifiers come from elsewhere and stay as they were. The script checks the framework's groups at
  the end. It needs Xcode's Metal Toolchain and git-lfs, and
  takes hours and about 55 GB of disk for the work directory (about 34 GB of it the checkout). To check that a build has
  the decoders: its dSYM has `_ff_h264_decoder` and `_ff_aac_decoder`, and the decoders' class and option names
  (`H264 Decoder`, `AAC decoder`, `nal_length_size`, `dual_mono_mode`) are in the executable and not in CEF's own.
  Chromium's FFmpeg leaves its log messages out of release builds, so those are not a test. The distribution has the
  same files as CEF's own.
- Release bundles always include CEF. Only debug builds can be made without CEF, with `YARDLET_WITHOUT_CEF=1` (the panel
  is the WebKit preview).
- The script sets `YARDLET_CEF_DIR`, so `Package.swift` includes the host and helper targets. Without this variable
  (`swift build`, `swift test`) those targets are left out.
- `scripts/sign-app.sh` signs the assembled bundle from the inside out: the framework's dylibs → the framework → the 5
  helpers → the host → the MCP executable → the app. Each bundle is signed with the identifier in its own Info.plist, so
  QA copies (`prepare-qa.sh`) take the same path.
  - Ad-hoc (the default, with no `YARDLET_SIGNING_IDENTITY` or with `-`): each part has an
    identifier-based designated requirement (`com.zzunkie.yardlet.helper`, `….helper.gpu` and so on,
    `com.zzunkie.yardlet.browser-host`, `com.zzunkie.yardlet.mcp`), no hardened runtime.
  - Certificate (a name, part of a name or a SHA-1 in `YARDLET_SIGNING_IDENTITY`): each executable gets the hardened
    runtime (`--options runtime`) and the entitlements in `Packaging/Entitlements`. This follows the signatures in the
    Chrome 155 bundle and Chromium's `chrome/installer/mac/signing/parts.py`: only the Renderer and GPU helpers get
    `com.apple.security.cs.allow-jit`; the other helpers (default, Alerts, Plugin) and the MCP have no exceptions; the
    host gets `com.apple.security.device.bluetooth` and `…usb` for passkeys; the app gets `…bluetooth` because it is
    responsible for the host's Bluetooth; and, because permission requests from commands the app starts (harnesses,
    their tools, terminals) count as the app's in macOS, the app gets `com.apple.security.automation.apple-events`,
    `device.audio-input` and `device.camera`, with Info.plist usage description strings (Claude Code declares Apple
    Events and the microphone, and the Claude app, the Codex app, VS Code, Cursor and cmux have the same three. Without
    the entitlement, tccd refuses a hardened runtime app without asking). Libraries follow the hardened runtime of their
    process. Developer ID certificates sign with a secure timestamp (`--timestamp`, Apple's timestamp server), other
    certificates without one (changed with `YARDLET_SIGNING_TIMESTAMP`). For notarization, `scripts/notarize.sh` (README
    "Signing and notarization") first checks every Mach-O for Developer ID, timestamp, hardened runtime and no
    `get-task-allow`, and checks the notarytool keychain profile (default `yardlet-notary`; if it is missing, the script
    shows the `store-credentials` command and stops). It then submits the app (zip) with `notarytool submit --wait` and
    staples it, signs a DMG holding that app and an /Applications link with the app's certificate, submits and staples
    that too, and checks both with `spctl`.
  - Profile (`YARDLET_PROVISIONING_PROFILE`): added as the host's `embedded.provisionprofile`. The script checks that
    the profile's App ID is `<team ID>.com.zzunkie.yardlet.browser-host`, that its team matches the signing certificate
    and that it has not expired, that it lists the signing certificate (otherwise AMFI would stop the host on every Mac),
    and adds `com.apple.application-identifier` and `com.apple.developer.team-identifier`
    to the host's entitlements. The app itself uses no restricted entitlements, so it needs no profile.
    `keychain-access-groups` for Touch ID is added only when the groups the CEF framework expects
    (`scripts/cef-webauthn-group.sh list`) start with this team's prefix. In the distribution they are
    `.org.chromium.Chromium.webauthn` and `…-uvk`, so it is not added (if it were, the profile would not allow it and
    AMFI would block the host from running).
  - Touch ID keychain groups (`YARDLET_PATCH_CEF_WEBAUTHN_GROUP=1`, only together with a profile, off by default;
    `release.sh` requires the profile and sets it): in the copy of the CEF framework placed in the bundle, it changes
    the two constants to `<team ID>.com.zzunkie.webauthn` and `…-uvk` at the same lengths (31 and 35 bytes) (the
    downloaded distribution and its pinned hash stay as they are), and adds those groups to the entitlements; the
    "Expected value" in host.log then names the changed group. A CEF build that already has these groups needs no
    change, and the script leaves it as it is. The names are permanent: the passkeys people make are keychain items
    of that group, and Chromium finds none outside it, so a build naming another group would lose them all.
    `release.sh` checks that each release's host holds the profile and exactly these two groups.
- Updates: if the installed app has a team signature (Developer ID), `stage-update.sh`, Install Update… and the install
  script require the new build to meet the installed app's designated requirement (the same identifier, the same team)
  (the same rule as Sparkle). An ad-hoc installed app accepts any Yardlet build with a valid signature.
- To move to a new CEF: change the CEF branch and commit in `build-cef.sh`, build, publish the archive under a new
  release tag, change the version, URL and both hashes in `build-app.sh`, confirm by starting the host that the C API
  hash (`CEF_API_VERSION`) matches, and run `scripts/browser-host-qa/run-check.sh`, once more with
  `--ui-fixture-browser-check-only=media`.

## 8. File locations

| Path | Contents |
|---|---|
| `~/Library/Application Support/Yardlet/Browser/Default` | Default profile (cookies, storage, cache; each profile's disk caches are capped, [BROWSER_SESSION_ISOLATION](BROWSER_SESSION_ISOLATION.md) section 5), which tasks share: tasks in the shared profile, tabs without a task, and the mailbox's panel |
| `~/Library/Application Support/Yardlet/Browser/Profile-<UUID>` | Named profiles the person creates (Chromium opens only folders directly under the root cache as disk profiles). `TaskProfiles.json` records each profile's UUID and name, and which tasks use it. When it can't be read, no folder is deleted, and the named profiles whose folders are there are listed again as Profile 1, Profile 2. Deleting a named profile moves its tasks' tabs to the shared profile; its folder is deleted once the host has let go of it. Legacy `Task-<key>` folders from earlier versions are treated as unused and cleaned up the same way. A removed folder is moved into `Browser/Removed task profiles` and deleted there off the main thread ([BROWSER_SESSION_ISOLATION](BROWSER_SESSION_ISOLATION.md) section 4) |
| `~/Library/Application Support/Yardlet/Browser/AddressHistory.json` | The address field's history of every task's tabs: pages with their visits and titles, and past searches (section 3, "Address suggestions") |
| `~/Library/Application Support/Yardlet/Browser/Home` | The host's `CFFIXED_USER_HOME`. Files Chromium writes outside the cache path (`CEF/User Data`, `Google/RLZ` and so on) collect here |
| `~/Library/Application Support/Yardlet/Browser/Logs/host.log` | Host standard error (starts over past 4 MB), `chromium.log`. Each of the host's own lines starts with its local time as Chromium's lines carry it (`[MMDD/HHMMSS.mmm]`, `HostLog`), so a line reads against what the person saw and when |
| `~/Downloads` | Downloads |
| `$TMPDIR/<bundle id>.browser-host.*` | Chromium's temporary folders (the OS cleans them up) |
| `/var/folders/…/X/<host bundle ID>.code_sign_clone/code_sign_clone.XXXXXX` | A copy of the host bundle Chromium makes when a host starts (an APFS clone with only the executables hard-linked). It keeps the running host's signature valid when an update replaces the bundle. When the host ends, Chromium's cleanup Helper deletes it (section 3, "Shutdown"). Copies from hosts that were forced to end remain, and macOS dirhelper deletes them after 3 days. Once the copy exists, the host's executable path that the kernel reports (`proc_pidpath`) can point into the copy |

Yardlet makes the `Browser` folder, `Default`, `Home` and `Logs` before it starts the host, and hands the host their real
paths (absolute, through every link, without a trailing slash; `BrowserHostPaths.makeDirectory`), which the host makes and
resolves again before Chromium starts. Chromium ends its process at once when it cannot create its cache folder, and opens
a profile on disk only inside the root cache as it names it, so a folder that cannot be made stops the start with a message
that names it instead: Yardlet's error when it starts the host, or the host's `failed` and a line in host.log.

## 9. Security

- Frames are received over Mach. For each run, Yardlet does a bootstrap check-in under the name
  `"<bundle id>.browser-host.<pid>.<128-bit random>"` and passes the name and a 256-bit token to the host in environment
  variables. For each received message, it checks that the PID in the kernel-attached audit token is the host it started
  and that the token matches, and drops the message otherwise. Even with the installed app and a QA app running together, the names do not collide.
- Yardlet sends commands over a local socket pair. A team-signed host verifies the sender before starting Chromium. A write to a closed socket returns an error.
- A team-signed host carries a launch constraint that only Yardlet may be its parent, so macOS ends a host started any
  other way before `main`. To check a signed build, `Yardlet --check-browser-host` starts the bundle's own host as the
  browser panel does, in `$TMPDIR/Yardlet-Browser-Host-Check` with the mock keychain, waits for Chromium's `ready`,
  shuts the host down and exits with 0, or with 1 and the reason and the end of host.log. It takes no other input and
  starts nothing else. `.github/workflows/release-check.yml` runs it on each draft release's disk images.
- The helper sandbox is on. If the framework and helpers are outside the host bundle, the sandbox stops the GPU helper
  from loading the framework.
- URL policy, new windows and the quarantine attribute on downloads: section 3. Certificate errors use CEF's default (a
  blocking page); HTTP authentication uses Chromium's own sign-in window (section 3, "HTTP authentication").
- The mock keychain trade-off: section 3.

## 10. Known limits

- **Accessibility:** moving element by element (VO+arrows), reading, pressing, focus, setting values, choosing in a
  select, and scrolling into view work (section 5). The following do not:
  - VoiceOver web navigation: the rotor's heading and link lists and quick navigation
    (`AXUIElementsForSearchPredicate`), and moving by character, word and line with text markers. This is why the root
    is exposed as a group rather than an `AXWebArea`.
  - Live region announcements, slider increment and decrement (AXIncrement/Decrement).
  - Scrolling scroll areas inside the page, and reflecting CSS transforms in positions: elements show at their previous
    position until redrawn.
  - Focus and setting values inside a cross-origin iframe.
- **Profile lock:** when two Yardlet instances using the same user home (for example the installed app and a development
  build) open the browser at the same time, the second host cannot start because of Chromium's profile lock
  (`cef_initialize returned 0`, "Opening in existing browser session." in the log). This is why QA runs use separate
  temporary homes.
- **Lag while the width changes:** while the panel's width is dragged, the page follows late, by the time the renderer
  takes to lay out and draw at the new width. When widening, a white strip shows on the right; when narrowing, the right
  of the page looks cut off; both settle once the drag stops (QA `resize` measures it). CEF sends only one size change at a time to the renderer (`hold_resize_`), and
  the windowless view has no mechanism, like a Chrome window has, for waiting for a frame at the new size before drawing
  the window.
- No trackpad edge bounce (rubber-band) and no swipe to go back (CEF wheel events carry no phase information). No smart
  zoom (double tap) either.
- Web notifications do not show. The browser process starts with `--disable-features=NativeNotifications`
  (`disable_native_notifications`, appended to `disable-features` among the extra switches), so Chromium does not create
  the system notification bridge, which would connect the host and `Yardlet Helper (Alerts)` to macOS notifications and
  ask for permission at every start. There is no public CEF API that passes web notifications on as Yardlet
  notifications.
- No dragging out of the page and no extensions. DevTools opens in a window of its own, not docked in the panel.
- Camera and microphone ask through the permission bar (section 3, "Permission requests"). QA checks only up to Block on
  the bar, because allowing would put the macOS permission window on the person's screen, so the macOS step after
  allowing and real video and sound are not covered by QA. Screen sharing (`getDisplayMedia`) is denied, since there is
  no window to pick from. Location and notifications can be allowed on the bar, but the host and Yardlet have no
  location usage description, and web notifications do not show (above).
- External app addresses (`mailto:`, `tel:`, `zoommtg:`, `slack:` and so on) open or ask as in Chrome (section 3,
  "External app addresses"). Remaining differences: (1) When such an address is typed into the address field, Chrome
  opens the app, but Yardlet blocks it. (2) "Always allow" is stored in the tab's profile, so with named profiles it
  is per profile (Chrome has one profile). (3) Requests that come from the agent's input ask the person even for mail links
  and sites set to "always allow" (Chrome has no agent). QA swaps the opening function for a recorder, so it does not
  open a real app.
- Blocked popups return `null`, as in Chrome. Unlike Chrome's retained navigation, the address-field menu
  opens their URL in an independent tab without an opener. CEF's public callback does not expose the original
  POST body or opener-suppression bit. To complete an opener-dependent sign-in or payment, allow the site
  and retry its original action. Site exceptions belong to the browser profile and can be removed in the menu.
- Chrome's "Leave site?" question on closing a tab is asked only when the person closes the tab in the panel (section 3, "JS dialogs"). The agent closing a tab, archiving or deleting a task, and quitting the
  app close without asking (Chrome also asks when a window is closed or the app quits). A page that does not answer
  within 1 second is closed without asking.
- `showDirectoryPicker()` arrives as the file open window. This is because CEF does not handle folder selection
  (`ui::SelectFileDialog::SELECT_FOLDER`) (NOTIMPLEMENTED in `file_dialog_manager.cc`, which opens in the default mode).
  `<input webkitdirectory>` gets the folder window.
- Full screen (`requestFullscreen`) works only within the panel's page area. It does not make the window full screen (no
  CEF `on_fullscreen_mode_change`).
- Remaining differences in password fields (secure input and the Roman input source limit, section 4):
  (1) Unlike Chrome, the Claude app and the Codex app, Yardlet does not turn off the input method itself (`inputContext`
  nil). Composing input methods such as Korean and Japanese drop out through the Roman input source limit, and dead key
  composition in Roman input sources stays, as in Safari. (2) If a script changes `type` while the field has focus (a
  "show password" button that does not move focus), the previous state stays until the next focus change. Chrome also
  treats a field that was once a password field (`TEXT_INPUT_FLAG_HAS_BEEN_PASSWORD`) as a password field, and CEF's DOM
  API does not give that flag. (3) QA does not see the real input source switch to Roman and back: that happens only in the
  frontmost app, the QA app does not become the active app, and to avoid changing the person's input method QA only
  checks the order of turning on and off with a recorder (`BrowserSecureInputRecorder`) (section 11).
- Passkeys: there is no iCloud Keychain, and Touch ID exists only in builds signed with the browser host's profile, as
  releases are (section 7; the reasons are in section 3). The passkeys Touch ID saves stay on that Mac: like Chrome's
  profile passkeys, they are neither synced nor backed up. An immediate request for which the site has no passkey goes straight to the QR sheet, as in
  Chrome (section 3, (2)). QA checks placing the dialog over the panel and raising it again in front of the Yardlet
  window through the window server's front-to-back order (section 3, "Chromium's windows and tabs"), but not real clicks
  or handing over activation (the QA app starts in the background and does not become the active app; the rules are in
  `ChromiumWindowPresentationTests`). Registering and signing in end to end with a real USB security key or phone is not
  checked.
- Up to 9 tabs per task. If the agent uses the tab the user is looking at, input can mix (the agent can work in a
  background tab with `browser_tab_new`). Browser tabs reorder by dragging in the side panel's tab strip, as other panel
  tabs do; there is no detaching a single tab into a window (the whole browser can move to one, section 3, "Browser window (pop-out)"), renaming tabs or muting. With focus on the page, ⌘1–⌘4 do not select tabs (the window's keys get them
  first). Icons are not saved, so after a restart a tab shows a globe until its page opens.
- New windows (section 3, "New windows"): pop-ups without a user gesture require a site exception, and window size requests are
  not used; the window opens as a tab. In a task with 9 tabs, or for a tab outside any task, the opening tab goes to the
  address, so there is no `window.opener` in that case. Blocked-menu requests instead stay listed for retry when a tab becomes available.
- Chromium's own card and address autofill is off (save offers, its suggestion list, form history; section 3, "Autofill
  save offers"), since Chrome's screens for these attach to a browser window. Cards and addresses are kept and filled by
  the vault's wallet instead: the panel's bar offers the saved ones when an empty card or address field takes the focus,
  and offers to save a card or address the person sends (`VaultWallet`, `BrowserHostPaneVault`;
  [BROWSER_VAULT_DESIGN](BROWSER_VAULT_DESIGN.md) section 18). Payment Request (Google Pay and Apple Pay buttons, Secure
  Payment Confirmation) is not available to pages (section 3, "Payment API (wallet buttons)"): Chromium shows its sheet
  only when the tab's Chrome window is active (`ChromePaymentRequestDelegate::IsBrowserWindowActive`). So sites that take payment
  only through wallets cannot be paid on, while payments where a card is entered work.
- JS dialogs and file choosers of a tab no panel shows stay open until the agent answers or the person shows the tab
  (section 6; section 3, "Tabs that wait on the person"). Permission requests wait until the panel shows that tab or the
  agent closes them (only the person allows). Download notices also show only when there is a panel.
- QA does not open the chooser placed over the page as a child window of the panel's window: the system's window would
  appear on the person's screen, so QA uses a recording presenter instead (section 11, `person-first`). A passkey window
  takes the keyboard when it is placed while Yardlet is in front (`ChromiumWindowPresentation`), so one that the agent's
  click opened can take what the person was typing, since a security key's PIN and Escape need the keyboard.
- **One dialog log line:** when a page's new window opens in the same tab (a task with 9 tabs, or a tab outside any
  task), CEF may log `Default dialog implementation requires a parent window handle; canceling the JS dialog` once on
  that page's next main-frame navigation. None of Yardlet's four JS dialog handlers (on_jsdialog,
  on_before_unload_dialog, on_reset_dialog_state, on_dialog_closed) is called, the navigation goes ahead and the person
  sees nothing: it is CEF's internal handling of the cancelled new window, not a dialog that could be sent to Yardlet.
- Each host logs one line `sandbox_extension_issue_file_to_process failed … Operation not permitted` at start. No effect
  on features has been seen.
- Shutdown hang: a host can stay inside `CefShutdown` after Chromium's child processes ended, with Chromium worker
  threads blocked on file calls (`getxattr`, `link`) on profile files. Yardlet ends it with SIGKILL after 5 seconds, so
  only that host's bundle copy remains. It happens when the profile is under `~/Desktop`, which macOS protects, so QA
  homes go under `$TMPDIR` (section 11). The installed app's profile is under `~/Library/Application Support`.
- Frame delivery: the host sends each new IOSurface in a Mach message without waiting (if the queue is full, only that
  frame is dropped), and Yardlet receives frame events on the pipe queue as they come (section 2), so a tab without a
  panel never blocks the CEF UI thread.
- Copying for accelerated drawing: the IOSurface from `on_accelerated_paint` cannot be used outside the callback (CEF's
  pool), so the host copies it into its own ring with a Metal blit and waits for it to finish, which costs the CEF UI
  thread a fraction of a millisecond per frame. Making it asynchronous with a completion handler could cut that.
- Scroll frame rate: on a 120 Hz display requestAnimationFrame runs at 120 fps, but wheel and Page Down scrolling run at
  60 fps (QA `run-perf.sh`). CEF OSR's BeginFrame runs at 120 Hz, so this looks like a rule in Chromium's compositor
  that halves frames for input scrolling; which feature it is (`cc` frame rate estimation, `viz` FrameRateDecider and so
  on) has not been found.
- The bundle is large, about 300 MiB, most of it the host.

## 11. QA

In a DEBUG bundle, the tools in `scripts/browser-host-qa/` check the real panel, host and CDP paths.

```sh
./scripts/build-app.sh
QA="$TMPDIR/browser-host-qa"; mkdir -p "$QA"
./scripts/browser-host-qa/prepare-qa.sh .build/Yardlet.app "$QA/Yardlet Browser QA.app" com.zzunkie.yardlet.browserqa
./scripts/browser-host-qa/run-check.sh "$QA/Yardlet Browser QA.app" "$QA/run1" \
    --ui-fixture-browser-grace=12 --ui-fixture-browser-accessibility-idle=6
./scripts/browser-host-qa/cleanup-qa.sh "$QA/Yardlet Browser QA.app" "Yardlet QA builds $(date +%F)"
```

`--ui-fixture-browser-check-only=certificate` checks what the browser says of a page's certificate, which the vault asks
before each use ([BROWSER_VAULT_DESIGN](BROWSER_VAULT_DESIGN.md) section 6.2): a self-signed site let through, an ordinary
https site and a window it opens (`https://example.com`, so it needs the network).

`--ui-fixture-browser-check-only=devtools-popout` (`BrowserHostDevToolsQA`, QA path `/devtools`) checks the DevTools
window and the browser window: the ⋯ menu's item opens one DevTools window for the tab (a window of the host that
`CGWindowListCopyWindowInfo` counts) that the agent tools do not take for a dialog, the front end loads and titles it
`DevTools - ‹address›` (host.log), Inspect Element ends the page's menu and keeps one window, the item and ⌥⌘I on the page
toggle it, and closing the tab closes it. It then moves the browser to its own window and back, by Dock Back and by
closing the window: the same tab shows there, the page keeps a mark set by script, its scroll position and a typed value
(no reload), the agent's calls still reach it and DevTools opens from the window. `popped-out-window.png`,
`side-panel-while-popped-out.png` and `docked-page.png` are kept.

`--ui-fixture-browser-check-only=everyday` (`BrowserHostEverydayQA`, QA path `/everyday`) checks the panel's everyday
browsing: a link's address shows at the lower left while the pointer is over it and goes after; a ⌘-click and a middle
click open the link in a tab behind, and a web page's `file:` link opens none; the page's menu on the link, the image, selected text and the page itself (caught
before the panel would show it, so no real menu opens) carries what Yardlet lays out as Chrome's, with no View Source
and no mnemonic; zooming shows 110% in the address field and its button resets it; a reload ignoring the cache loads
the page again; Match Case finds fewer matches; ⌘T from the address field opens a tab in the panel. The panel with the
zoom, Match Case and a link's address shown is kept as `panel.png`. Print, Copy Image's pasteboard and Save Image As…'s
save panel are not run: each would show a system window or change the person's clipboard.

`--ui-fixture-browser-check-only=screenshot` (with `--ui-fixture-browser-agent-visible=3`, `BrowserHostScreenshotQA`)
takes the agent's screenshots of a tab no panel shows, left as an agent's tab is left between calls: scrolled after a
single-page app's history navigations, hidden after the agent's window, hidden while memory is critical, shown in the
panel and the panel closed, hidden while other tasks' tabs hid after it, resized back while hidden at the turn's end,
hidden by its engine while Yardlet takes it as shown, and two tabs in turn. Each picture must come back within 10
seconds, a hidden tab's too (Chromium keeps a tab it captures drawing).

`--ui-fixture-browser-check-only=remote-frames` (with `--ui-fixture-browser-agent-visible=3`,
`BrowserHostRemoteFramesQA`) checks the pictures a remote device gets (docs/REMOTE_PROTOCOL.md, section 15.25) of a dark
page with a 2D canvas, a WebGL canvas and a video, in an agent's tab no panel ever showed: hidden and then watched, at
the sizes a side panel or a phone asks for, reloaded, while other tasks' tabs hid after it and memory is critical, and
after a handoff in a task the host's window does not show. It also takes pictures as fast as they come while the agent
takes eight screenshots of the page, which keeps drawing (a wrong one is kept as `during-a-screenshot-….jpg`; a Mac
without a GPU draws no WebGL before, during or after them, which that check allows). The check allows the pages the
agent asks to open itself. Each
picture must hold the page's colors at their places, and
the window another Mac opens over loopback must draw them in its panel, in light and dark, at the panel's size, which
the picture follows when the panel resizes.

`--ui-fixture-browser-check-only=remote-copy` (`BrowserHostRemoteCopyQA`, QA path `/remote-copy`) checks what a remote
device copies from a task's tab (docs/REMOTE_PROTOCOL.md, section 15.25, `tabCopied`), with this Mac as a host on
loopback and another Mac's window following it, whose clipboard is a named pasteboard of the QA's own: the window's
clicks on the page's Copy buttons (`navigator.clipboard.writeText`, and `execCommand('copy')` on a textarea the page
selects, tried only once the first has arrived, since Chromium's own would write this Mac's clipboard), its ⌘C on a word
its double click selected (through the page view's own key handling) and its Cut on a field's text must arrive there,
and the cut text must leave the field; a password field's selection must not arrive by ⌘C or Cut; the page must take no
copies once the window goes (its next document has no script); and this Mac's clipboard must not change (only its
`changeCount` is read). `watchedPageHasFocus` in `result.json` records that the watched page has no focus without a panel
here, which is why Chromium refuses that page's own `navigator.clipboard.writeText`.

`--ui-fixture-browser-check-only=remote-tab-perf` (`BrowserHostRemoteTabPerf`, QA path `/remote-perf`) times what a
phone sees of a task's tab (docs/REMOTE_PROTOCOL.md, section 15.25) through the real server, bridge and host: a phone's
watch (390 by 844 CSS pixels, pictures of at most 1,170 by 2,532 pixels) over loopback, and through loopback links that
delay and narrow the bytes as a path through the relay does (40 ms each way at 20 Mbit/s, and 100 ms at 5 Mbit/s), each
with one frame in flight and with two. The phone decodes each frame before it acknowledges it, as the phone apps do. On
each link it scrolls the long page ten times a second and types five characters a second, and `remote-tab-perf.json`
records the frames a second, the time from each input to the first decoded picture that shows it (the page counts its
wheel and input events in two colored blocks at the top), the bytes per frame, the frames whose top bar is not where
the page draws it (a picture taken off the visible page), and the CPU the app and the browser host used. It also times
one picture's steps alone, and screenshots at other qualities, scales and formats. `--ui-fixture-remote-tab-interval=<seconds>`
tries another shortest gap between looks.

`--ui-fixture-browser-check-only=browser-use` (`BrowserHostBrowserUseQA`) checks the agent's use of the
browser: screen size emulation (presets, kept after a new load, reference clicks, screenshot size, color scheme, kept
after a full-page screenshot, desktop, a size larger than the panel drawn shrunk with the person's clicks landing in the
right place, end of turn, the person's menu), reading, reference clicks and typing in iframes and shadow DOM, handoff
(waiting, the panel bar, I'm done, Decline, text, time limit, end of turn), and the snapshot size for each QA page
(`snapshotSizes` in `result.json`).

`--ui-fixture-browser-check-only=select-popup` (QA path `/select-test`, served by `form-server.py`) checks that a
`<select>` dropdown opens at the right place and that an option can be picked, in both a top-level page and a
cross-origin iframe (OOPIF). The test sends an on-screen viewport with a 1920×1080 monitor rect before clicking, so
`render_get_screen_info` returns the monitor bounds rather than the view size, and verifies that `window.screen` matches
the monitor. After clicking the `<select>`, it captures `popupRect` while the popup is open and checks that it falls
within the view's bounds near the element. The cross-origin iframe is served from a different host (flipping between
`127.0.0.1` and `localhost`) so Chromium renders it in a separate process. Screenshots of the open popup and the picked
result are saved as `select-popup-open.png`, `select-popup-picked.png`, `select-popup-iframe-open.png` and
`select-popup-iframe-picked.png`.

The QA app starts with a separate bundle ID (including the host and helpers inside it), a temporary home,
`--ui-fixture=conversation`, `open -g` and `YARDLET_QA_BACKGROUND=1`. With that variable (`QABackground`) set, the app
is an accessory app that does not appear in the Dock, the menu bar or ⌘Tab, it does not become the active app, and its
windows are placed outside the bottom left of every screen. Notification clicks, Dock bouncing, update notices and
handing activation to the passkey window follow this variable too, and the host, which inherits the same variable, keeps
Chromium's windows (passkey) off screen and does not activate them, so the person never sees or types into them. Only `run-perf.sh` keeps the window on screen
(`--ui-fixture-browser-perf`), because it has to measure the display's frames, but it does not activate it. Run it when
the person is not using the Mac. The showcase capture (`scripts/showcase/capture.sh`, `--ui-fixture=showcase` and
`--ui-fixture-ignore-pointer`) also captures the window from the display, so it keeps the window on screen without
activating it; the window goes behind the person's windows, and clicks pass through it. Whether it finishes
or is interrupted, `run-check.sh` ends the app it started and that app's process tree by PID, and records a failure if
any process inside the bundle remains. After it finishes, it also checks crash reports left by this QA bundle's
processes (`~/Library/Logs/DiagnosticReports`, picked out by the bundleID in the report's first line,
`crash-reports.txt`) and leftover host copies (section 8), and records a failure if there are reports other than for
renderers the fixture ended on purpose (`intentionalRendererCrashes` in `result.json`, `Page.crash` in `input`) or any
leftover copy. It exits 1 when any of these fail, when the app is still running at the deadline, or when
`verdict.sh` finds a failed check in `result.json`, no checks at all, or no `markers/finished` (a run that stopped
early); a run that prints `FAIL` never exits 0. With `YARDLET_PROVISIONING_PROFILE` set, only the host keeps its original App ID to match
the profile, and the app itself and the helpers change to the QA ID. The profile and CEF patch variables are passed
through to `sign-app.sh` unchanged. Cookies use QA's mock keychain, but Touch ID registration and authentication use the
real team's keychain group and the person's fingerprint (README "Signing and notarization"). `run-check.sh` measures the
process tree's memory and wakeups at each step, and at the end checks that no process is left. `cleanup-qa.sh` removes
the LaunchServices registration and moves the bundle and preferences files to a trash folder. It cannot remove
notification registrations (`usernoted`'s store cannot be cleared by any public means). So QA bundles are never
registered for notifications in the first place: the app itself does not use Notification Center under a QA ID or with
`YARDLET_QA_BACKGROUND`, and the host and helpers do not connect to macOS notifications, as described in section 10
above. For the person to look at it, `qa-launch.sh` starts only the fixture and brings the window to the
front. A QA window started in the background can be covered by other windows, so `run-check.sh` and `run-latency.sh`
pass `--ui-fixture-browser-ignore-occlusion` (DEBUG) to make the panel draw regardless of occlusion (occlusion itself is
checked by `BrowserHostVisibilityTests` and the minimize step of `run-perf.sh`). Right before the last step, the agent
tools open `/tall` (4,086 px in an 800 px viewport, each band a different color) in a tab without a panel and capture it
with `fullPage`, then check that each band's center color appears once and in order, that the image is the page's size,
and that afterwards the tab's size and the page's `innerHeight` and height are unchanged (`fullpage-screenshot.png`).
In the last step of `run-check.sh`, with the panel closed, the agent opens and uses a tab, while another
tab's size is changed 30 times so that surface IDs are reused, and then the panel opens. For each size it checks that a
frame of that size shows, and that the panel shows the agent's page at the panel's size. "tabs: side-panel tabs" checks ⌘T, a tab the agent
opened in the background, bringing that tab to the front and closing it, ⌘⇧T and closing. The pane
(`BrowserHostPaneController`) follows the workspace's `panels` with `withObservationTracking` (`followPanel`) rather
than SwiftUI `.onChange(of: key)`, which runs once per frame and drops a second change in the same frame; in a QA window
that is not drawn, frames rarely advance. If this step fails with "new tab in front false" or "pane key …/-1", start
with `/usr/bin/log show --predicate 'eventMessage CONTAINS "multiple times per frame"'` for the same time.

`--ui-fixture-browser-check-only=input` (QA path `/login`) records in `input.json`: focus, caret (the caret column in
frame pixels) and typing in a plain field and a password field, focus after the same pane shows another tab, focus and
the password field caret after the page changes (new documents `/login?autofocus=pass` on the same site and on another
site (`localhost`), the cross-site iframe `/login-frame`, back, and Enter in the real address field) and navigation
while the panel does not have the keyboard (the page does not get focus), the age of input events the page received
(`performance.now() - event.timeStamp`), whether the renderer survives SPA navigation (pushState and new content) after
a click and after Enter, the page height while loading, and the header status and host.log line after `Page.crash`. The
same step also checks the password field's secure input (section 4). The QA app (`QABackground`) and the
checks do not touch real secure input or input sources; they record the order of turning on and off with a recorder
(`BrowserSecureInputRecorder`, which counts the window as key): turning on and off, and turning off as many times as
turned on, on clicking a plain field and a password field, when the panel loses and regains the keyboard, on each page
navigation above (the password field in a cross-site iframe, a page restored from the back-forward cache
(`window.__restored` of `/login`), Enter in the address field), on a page without fields, on autofocus while the panel
does not have the keyboard, with two tabs each keeping their own field, on renderer exit and reload, on host exit and
reopening, and on closing the panel (`secureInput.calls` in `input.json`). While it runs, `run-check.sh` checks whether
this run's processes hold real secure input (`kCGSSessionSecureInputPID` at the IORegistry root) and records a failure
if they do (`secure-input.txt`).

Performance is measured with `run-perf.sh <QA app> <output>/perf-1` (`BrowserHostPerfFixture`). It moves the window to
the display with the highest refresh rate and sets it to 1400×900 (panel 420×768 pt), and writes to `perf.json`: from
opening the panel (cold, warm, a new tab in a running host) to the first frame; on `/large`, the frame count and the
delay from drawing to screen for precise wheel input at 120 and 240 events/s and for Page Down; the frame count of
`/animation` and the page's own rAF count; 2 seconds with the window minimized and after restoring; 40 changes of the
window height (time to a frame at the new size, footprint before and after); and the footprint after the panel is closed
and its tab hidden. For each step it keeps the process tree's CPU and footprint (`samples/`), and a host `sample` during
the animation. The QA home is `qa-home`, a sibling of the output folder. To keep homes from overlapping with another QA
running at the same time, use a different parent for the output folder (profile lock).

Latency is measured with `run-latency.sh` (`--ui-fixture-browser-latency`). On the real panel and host, both with the
main thread idle and with it as busy as the installed app while a task streams (a 17 ms block 28 times a second), it
records in `latency.json` the draw-to-screen delay and the interval between frames placed on screen for an animation
page, and the wheel-input-to-screen delay for a long page. Input is put onto the main queue from another thread, like
window server events.

```sh
./scripts/browser-host-qa/prepare-qa.sh .build/Yardlet.app "$QA/Yardlet Latency QA.app" com.zzunkie.yardlet.latencyqa
./scripts/browser-host-qa/run-latency.sh "$QA/Yardlet Latency QA.app" "$QA/latency1"
```

`--ui-fixture-browser-check-only=idle-return` (`BrowserHostIdleReturnQA`, section 3, "Drawing (power)") shows a
page striped edge to edge on a white page (`/idle`) in the task's panel. First it goes back and forth to a second tab and
closes it: the person's new tab, a tab the page opens, the same with a second panel of the task kept out of the window,
and a tab the agent sized as a phone and pictured whole, whose turn ends while it is hidden; each time the panel must
show the tab it fronts, not the other tab's picture or white. Then it hides and shows the page again the ways an idle panel is:
the panel's view hidden (a covered window) and shown, the window resized while it is hidden, the window resized and the panel hidden or out of the window in the same moment, before the page drew at its new size (while 14 other tasks' agent tabs draw; the page must paint within 2.5 seconds, before the host's own retry), the panel closed and
opened again with a new view (also at another size), the tab discarded meanwhile, the task's views taken out of the
window and put back (also while still hidden, so the page loads again unseen), and the QA host's GPU process ended
while the tab is hidden and while it is shown. While the tab is hidden, Chromium is told memory is critical
(`Memory.simulatePressureNotification`), which drops its saved drawing of hidden pages. Last, a new panel opens off
screen on a tab the agent used a moment ago and then comes on screen. Each step checks that a new frame reached the
panel, at the view's size, showing the stripes rather than white. The stripes are content Chromium rasterizes in tiles, so a page shown again with its content not drawn shows white, as a site would (a page in one color is drawn as a solid color without tiles and would pass either way). Each step saves its frame as `<step>.png`.

With `--ui-fixture-browser-unpainted-shows=1` (or `=2`), the run covers the panel once and shows it again with the QA
host holding back the tab's frames until it has asked for one again (or hidden and shown the tab again), as when the
engine's frame for a show is lost, while the fixture asks for a frame every second as an agent's waiting screenshot asks:
the panel must paint the page after that step, not before, and host.log must say the
tab was shown without a frame and which step brought one (`lost-frame-<n>.png`).

`--ui-fixture-browser-check-only=memory-saver --ui-fixture-browser-memory-saver=4 --ui-fixture-browser-agent-visible=1`
(`BrowserHostMemorySaverQA`, section 3, "Memory saver") makes the level's time, the urgent protection and the
agent's unseen time 4 seconds and keeps eight tabs of
one task with no panel: two pages that hold memory and have an iframe from another site (one moved on to a next page, so
its history has two entries), a page whose CSP allows no script of its own, a page playing sound, a form the person typed
into, a page that opened a pop-up and that pop-up (sharing one renderer), and a PDF. It checks that the ordinary pages and shared-renderer tabs are
released and media, edited forms and PDF content stay, that the media tab, muted when it starts, reported its sound, and that once unmuted it shows its sound playing, stays, and is released when muted again; the host's process count and footprint before and after
(`before`, `afterDiscard` and `afterRestore` in `result.json`; run-check.sh samples too at the phase markers `saver-1-live`,
`saver-2-discarded` and `saver-3-restored`); that the saved address loads again when the
agent's tools use a discarded tab; that a panel showing a discarded tab loads it again; and that turning the setting off
loads the rest. Then, with the level's time an hour again, the agent's tools open four tabs of another task:
two no panel shows on screen (one in a panel attached off screen), one a panel shows on screen, and one the person opened.
It checks that none goes while the agent's turn goes on, that the two unseen ones go once it ended and the other two stay,
the process count and footprint before and after (`agentTabsBefore` and `agentTabsAfter`; phase markers
`saver-4-agent-turn` and `saver-5-agent-tabs-discarded`), and that the agent's next use loads an unseen tab again.
Last, four such pages saved with a third task come back as after a restart: only the one in front loads,
the others hold no renderer (`restoredTabs` in `result.json`, phase marker `saver-6-restored-tabs`), and a tool that
names one by `tabId`, `browser_tab_select` and a panel showing one each load it.

`--ui-fixture-browser-check-only=many-tabs --ui-fixture-browser-limit=20` runs through tabs of several tasks and a tab
with no room left in the browser (section 3, "Number of tabs"). It opens 20 tabs: one panel tab, 9 tabs each
in two other tasks (each in a named profile), and one tab the agent opened. It checks that tabs beyond 16 all
reach their pages and that the agent's 20th tab answers. Then it checks that when a 21st tab cannot open, the agent
hears the reason without waiting and the tab list says so, that the card shows the reason even when the panel shows that
tab after the failure, and that after a tab of another task is closed, "Try again" and `browser_navigate` open that tab
in its place. `--ui-fixture-browser-limit` (DEBUG) becomes the host's `--browser-limit` and lowers the bridge's limit
(`yardlet_cef_set_browser_limit`). host.log gets `tab not opened tab=21 reason=limit`.

`--ui-fixture-browser-check-only=media` (`exerciseMedia`) plays video on the QA server's `/media` as sites
do. `media-fixtures.swift` writes one-second H.264 and AAC files with AVFoundation: an MP4 with both tracks, one with the
video only, an M4A with the audio only, and the two tracks as fragmented MP4. The page plays each of the first three from
a blob address in a muted video element, as a site shows an attached file before posting it, and the fragmented MP4
through a MediaSource, as sites stream video. VP9 and AV1 recordings the page makes with MediaRecorder check that the
codecs CEF's own downloads have still play, VP9 through a MediaSource too. A file with audio passes only when its audio
was decoded (`webkitAudioDecodedByteCount`). The page's `canPlayType`, `MediaSource.isTypeSupported` and WebCodecs
answers are in `media` in `result.json`. With the build in section 7 all eight checks pass; with CEF's own download the
five H.264 and AAC checks fail (`DEMUXER_ERROR_NO_SUPPORTED_STREAMS`, `isTypeSupported` false), which is how the check
tells the two builds apart.

`--ui-fixture-browser-check-only=resize` drags the side panel's divider the way a person does, changing the width every
16 ms, from the widest width to the narrowest, and back to two thirds (section 3, "Frames during a resize").
The QA page `/responsive` has a red strip at its right edge and changes its number of columns with the width, and
`?heavy=1` adds 3,000 post cards to make layout heavy. Every 4 ms it reads the red strip's position in the frame on
screen, records whether that frame is the page laid out at its own size (not a frame shrunk with black bars) and the
difference from the panel width, and checks the time after stopping until the page is laid out at the panel width, and
the page's `innerWidth` and number of columns (`resize.json`, and the panel during and after the drag in
`resize-*.png`). No frame shrunk with black bars may reach the screen during the drag.

`--ui-fixture-browser-check-only=person-first` (`BrowserHostPersonFirstQA`) checks the person's screen (section 3,
"Tabs that wait on the person" and "The tab the person uses"). A confirm that a page opened in another task's tab waits
in that tab without a window sheet; the task becomes "Waiting in the browser"; one notification is announced (QA sends
no notifications, so it reads `AppModel.browserWaitAnnouncements`) and that task's panel is left on the tab; and the
dialog is still open 2 seconds later. A confirm in a tab behind the panel's, in the same task, waits with the tab marked,
shows over the page when the panel shows the tab, hides when the panel goes to another tab and shows again on return,
and the person's OK reaches the page. A file chooser in a tab behind waits, opens when the tab shows, closes unanswered
when the panel leaves, opens again on return, and the chosen file reaches the page (with a recording presenter in place
of the system's window). A chooser the agent's click opened waits only in a bar and goes with the agent's
`browser_file_upload`. After the person clicks their tab, the agent's new tab in front, its navigation without a `tabId`,
its tab list and a tool on the person's tab leave the panel as it is and say so; once 8 seconds (the `personUseWindow`
QA shortens) have passed, the panel follows the agent's choice. Then the agent works in the panel's tab: it is held, the
person's click neither reaches the page nor makes the tab theirs, a handoff lifts the hold and the agent's next call
holds it again, Take control gives the page to the person and the agent's next tool says so, and the turn's end releases
it. Captures: `person-first-marked-tab.png`, `person-first-dialog.png`, `person-first-agent-tab.png`,
`agent-hold-{wide,narrow}-{light,dark}.png`, `agent-hold-handoff.png`, `agent-hold-taken.png`.

`--ui-fixture-browser-check-only=address-suggest` (`BrowserHostAddressSuggestQA`) checks the address
field's suggestions (section 3, "Address suggestions") with a fake Google suggest service (`FakeGoogleSuggest`), so no
request leaves the Mac. The person types the QA host twice and another page once and reaches a third by a link; then,
typed into the field's editor as the keyboard types: the first character over the page's address and the next complete
the host inline, selected after the caret; the verbatim search and Google's suggestions come before pages; the dropdown
lies over the page and takes the hit there; ↓ moves and puts the row's text in the field, Escape returns to the first row
and its completion; ⇧fn⌫ removes a page from the history; Return opens the completed host and counts it as typed again;
a row opens when pressed; turned off, nothing is asked of Google and history rows stay. The QA app is never active, so its
window takes no first click: a row is pressed through accessibility there. Captures: `address-suggest-inline-*.png`,
`address-suggest-selected-*.png`, light and dark.

`--ui-fixture-browser-check-only=start-page` (`BrowserHostStartPageQA`) checks a new tab's start page and the
launcher's pages (section 3, "Start page"). A blank tab shows the start page with the address field ready and nothing to
offer, and the launcher offers no page. The tab then moves through three QA pages from the address field, a second tab
shows another and closes, and the address field's history gets a few other sites. A new tab offers the closed tab's page
first, then the pages the open tab moved on from (not the page it shows), and the sites visited most, one page each;
the agent's `browser_snapshot` of that tab reads none of it. A page picked there opens in the same tab and the start page
goes; on another new tab, the start page goes as soon as an address is entered. With two more tabs closed, the launcher
offers the latest closed first, and a page picked there opens in a new tab, shown. Turned off, nothing is offered and no
page is kept. Rows are pressed through accessibility, as in `address-suggest`. Captures: `start-page-empty-*.png`,
`start-page-history-*.png`, `launcher-empty-*.png`, `launcher-history-*.png`, light and dark.

`--ui-fixture-browser-check-only=tooltips` checks the names (tooltips) of the panel header buttons. SwiftUI
answers `.help` with AppKit's dynamic tooltips. The window's hosting view has one tracking-area owner
(`TooltipBridge.DynamicTooltipManager`), which returns the name at the point where the pointer rests through
`dynamicToolTipStringAtPoint:trackingRect:`. The check calls that method every 2 pt along the rows above the page and
checks, in the panel beside the conversation, the expanded panel and the review panel, that every button name comes back
and that a hit-test at that point reaches the button (that neither the title bar nor the page takes it). It then runs
AppKit's own path from a resting pointer to a shown name for each button (`TooltipDisplayProbe`): the pointer's readings
are set to the button's middle and the window is taken as one of an active app, which a QA app never has; everything else
is AppKit's own reading, and the tooltip window is never ordered in. The same runs for names outside the panel: the
title bar's sidebar button and others in the sidebar and conversation. Last it checks that the display delay AppKit uses
(`NSToolTipManager`'s `_getDisplayDelay:inQuickMode:forView:`) is 0.2 seconds.

A window can hold its names so that they never show under a real pointer, however long it rests. AppKit counts each scroll that starts in a window and each that ends
(`_disableToolTipCreationAndDisplay`, `_enableToolTipCreationAndDisplay`) and shows names only while the count is zero.
An animated scroll (SwiftUI's `withAnimation` scrolls, a mouse wheel's smooth scroll) counts its end only when it reaches
its target, so one that the person's own scrolling interrupts, or whose scroll view leaves the window, never does; nor
does a list scrolled just before it leaves the window. Every name in that window then stays hidden until it closes, while
a freshly launched app shows them all. `WindowTooltipRelease` brings the count back to zero when the pointer moves over a
window whose names have been held for 1.5 seconds with no scrolling in the last second, and AppKit then shows the name
where the pointer rests. The check holds the window's names as such a scroll does, checks that a header button's name
does not show, posts one pointer move, and checks that the names come back (after about 1.5 seconds) and show.
The same step first checks a page element's `title` too: whether resting the pointer on
`#tip` of the QA page turns CEF `on_tooltip` → the host's `tooltip` event → the panel view's `toolTip` into "Tooltip
text". The pointer goes to the center of the element's first box (`getClientRects()[0]`), since `#tip` (a `span` inside
a paragraph) can wrap onto two lines, and the center of the box around both would be over other text, for which
Chromium sends no tooltip.

`--ui-fixture-browser-check-only=external-links` checks links and HTML files other apps open with Yardlet as the default browser (section 3, "Default browser"). The QA app hands a QA page address and an HTML file it writes to itself through Launch Services (`NSWorkspace.open(_:withApplicationAt:)` with `activates` off, so it stays in the background), as another app's link reaches the default browser, and checks that each opens at its page in a new tab of the side panel of the task the window shows, and that no window of its own opened. Launching the QA bundle registers it with Launch Services as a browser (its record has `claimed schemes: http:, https:` and the `com.apple.default-app.web-browser` claim), which does not change the Mac's default browser; `cleanup-qa.sh` unregisters it. Bringing the app in front and the window steps (out of the Dock, opened again) are not run: the QA app is never active. A link that launches Yardlet is checked by hand: launch the QA bundle in the background with the address or file (`open -g -n -a <QA bundle> <address or HTML file> --args --ui-fixture=conversation`, the environment of `qa-launch.sh`); it should have one window, as a plain launch does, and start its browser host, which only a tab does.

`--ui-fixture-browser-check-only=tabs` runs only the browser tabs of the side panel ("tabs: side-panel tabs"). At the
end it ends the host with tabs open, as on app quit (`terminateHost`), and checks the number of `closed` events the host
sent for its tabs and that the panel tabs and remembered tabs are unchanged ("tabs: quitting keeps the panel's tabs").

`--ui-fixture-browser-check-only=compat` runs, on the QA server's `/compat`, what ordinary sites expect of a browser
(`exerciseCompat`). Checks: from the second download on the same page, the panel bar asks "Download multiple
files" and the files arrive once allowed (blob, data addresses, two at once); for a file address opened with
`target=_blank`, the empty tab closes after the download and the opening tab comes to the front; notification, location
and clipboard read requests show on the bar, and blocking them ends the page's request as denied (`denied`,
`PERMISSION_DENIED`, `NotAllowedError`); while a notification request the agent's click led to waits on the bar
(`compat.agentPermission`), the agent's snapshot, click and typing reach the page, the request is the
agent's while it works (`agentLed`), its accept is refused with the bar still up, and its close takes the bar down and
ends the page's request as `default`; it closes a location request the same way (`PERMISSION_DENIED`), both are asked on
the bar again afterwards, and on another site three closes in a row are followed by a fourth request refused without a
bar (recorded; the bar is in `compat-permission-agent-light.png` and `-dark.png`); a PDF opens in Chromium's viewer (the tab title is the file name); a
self-signed certificate shows Chromium's warning page instead of the panel card, and Advanced → Proceed opens the page;
there is no `PaymentRequest` and the page hides its wallet buttons; a pop-up
without a user gesture stays as one entry in the panel's "Pop-ups blocked" list and opens from there as a new task tab;
camera and microphone requests show on the bar, blocking ends them as denied, and a repeated request is denied without
asking; other apps' addresses follow Chrome's rules (a mail link opens without asking, a mail link opened in a new tab
leaves no tab, a phone link shows "Open FaceTime?" with the "always allow" box, does not open on Cancel, and opens
without asking after "always allow" and Open, an address no app opens does nothing, and the same phone link clicked by
the agent asks the person again and the agent is told so); the agent hears of the HTTP authentication window as a
sign-in window and closes it; Chromium's windows belong to their tab ("Chromium's windows belong to their
tab, and show over it", `compat.windowOwners` in `result.json`: it finds the tab of a sign-in window that appeared on a
background tab of another task, that window waits off screen because there is no panel, and the app is told to open that
task's panel at that tab. This task's agent neither hears of that window nor closes it, and meanwhile clicks, typing and
navigation work in its own tabs and the person's panel takes clicks too. The agent's clicks, typing and keys sent to the
tab under a window are not sent; the tools answer with a failure naming that window, the page's mousedown and keydown
counts are 0, and snapshot works. A window that appeared on this task's tab behind the panel waits, and when the panel
shows that tab it is placed over that panel, just in front of the panel's window, and the person's clicks do not reach
that page either. After a Yardlet window comes to the front, calling the click-handling path brings it to the front
again. When the tab is hidden the window hides too, and it comes back when the tab shows. The agents of two tasks each
close only their own windows); and when the person closes a tab that set "confirm before leaving", the "Leave site?"
sheet appears, Cancel keeps the tab, and Leave closes it in the host (host.log `browser closed tab=…`). QA does not open
other apps: a recorder (`RecordingExternalApps`) receives the addresses Yardlet would open, and only app names are read
from LaunchServices. Recorded only: permission states (`navigator.permissions.query`), full screen, file chooser modes
(`multiple`, `webkitdirectory`, the three File System Access functions), cookies and storage of cross-site frames (a
`SameSite=None` cookie in a `localhost` frame, `localStorage`, `hasStorageAccess`), HTTP basic authentication
(`/basic-auth`, user qa, password secret: the text of the host's window). Results are in `compat` in `result.json`; the
bars and the PDF, the warning page, the pop-up indicator and "Leave site?" are in `compat-*.png`. So that answers kept
in the profile, such as a camera block, do not carry over into the next run, each run uses a new QA home by using a
different parent for the output folder. The QA server also serves the same pages on a second port with a self-signed
certificate (HTTPS) (`openssl` creates the certificate in the output folder), and the page reports that address as
`window.qa.tls`. The QA bundle, QA home and output all go under `$TMPDIR` (the example above). If they are put in
`.build` inside a worktree under `~/Desktop`, macOS asks for Desktop folder access for every new QA bundle ID, and
meanwhile an `open()` of a file another process wrote can stay in `sandboxd`'s check, so the QA app hangs until the
deadline (and the host's shutdown can hang, section 10). So the QA app does not open files in the worktree. LaunchServices launches a bundle in `$TMPDIR` (`/var/folders/…`) as
`/private/var/folders/…`, so `qa-launch.sh` looks for both forms. Location, clipboard read, camera and microphone are
blocked on the bar before they reach macOS (Chromium does not ask macOS before the site is allowed; section 3,
"Permission requests"). Printing is not called, because the system print window would appear.

`--ui-fixture-browser-check-only=checkout` runs only card payment and card issuer verification (3-D Secure) (it is also
part of the full run). The QA server opens a second port as `localhost` (another site) to stand in for the
card issuer. It fills a card form (`/checkout`, Stripe's official test number 4242…, entered only on this loopback page)
and a shipping address form field by field, submits them and checks that the host is still there; that a device
information POST in a hidden iframe and authentication inside an iframe (`/checkout/frame`, the confirm button actually
clicked) go to the card issuer and come back by POST to the merchant and report through postMessage; that the whole page
POSTs to the card issuer and comes back (`/checkout/redirect`); that a card issuer window opened by a click answers
through `window.opener.postMessage` and closes itself (`/checkout/popup`); and that the host is still there through the
Payment Request of a wallet button (`/checkout/wallet`). A step that ended the host reopens it with "Try again", as the
person would, and continues with the next step. Each step is recorded in `checkout.json`; submitting the card form must not end the host
(section 3, "Autofill save offers").

`--ui-fixture-browser-check-only=visual-context` runs only element picking and marking up attached images
(`exerciseVisualContext`, QA path `/pick`). Checks: while picking, the edge pixels of the button under the mouse change
to the fill of Chromium's inspect mode (panel frame, `visual-context-hover.png`); a click attaches the element to that
task's composer draft (the selector finds only that element; HTML, styles, capture size) and ends the mode; clicks while
picking do not reach the page and clicks after it do; Esc and the button end it without attaching anything; typed
values, hidden fields, passwords and values the vault filled (QA reports them with `noteVaultValues`) are not in the
context text but replaced with "[saved value]", and the input fields in the capture have no text (the page frame does);
the markup editor, with its opening function (`ImageMarkupPresenter.open`) swapped so nothing appears on screen, draws
(`visual-context-markup-editor.png`), its marked-up copy takes the capture's place while the original stays, and the
next message numbers each capture. The composer chip is kept in the window image `visual-context-composer.png`, and the
text to send in `visual-context-draft-message.txt`.

`--ui-fixture-browser-check-only=isolation` runs only the profiles tasks use (`BrowserHostIsolationQA`,
[BROWSER_SESSION_ISOLATION](BROWSER_SESSION_ISOLATION.md) section 6).

`--ui-fixture-browser-check-only=import` runs only importing sign-ins from another browser (`BrowserHostLoginImportQA`,
[BROWSER_SESSION_ISOLATION](BROWSER_SESSION_ISOLATION.md) section 10). In the QA home's Application Support it creates a
fake Whale folder (cookies encrypted with a test password), a fake Firefox folder (a plaintext `cookies.sqlite` left in
WAL), and a fake Chrome folder whose `Local State` cannot be read, and passes that password instead of the keychain. It
checks the panel's page menu item and sheet (`import-sheet.png`), the profile order and the browsers it could not read;
that the chosen site's cookies go once each into the default profile, the panel's task and a task created later, in the
shape that browser stored them (Firefox's converted to Chromium's shape); that the site's earlier cookies are deleted,
while other sites and Firefox container and partitioned cookies do not come in; and that no values appear in the app or
host logs.

`--ui-fixture-browser-check-only=vault` runs only the vault (`BrowserHostVaultQA`): it puts test items into the app's
vault (in memory in QA) and, through the Yardlet MCP broker, checks filling, codes, masking, refusal and turning off on
the `/vault/*` pages, the CDP virtual authenticator, registering and using a Yardlet passkey, and, in that task's panel,
the person's save bar, key button, right-click items and header mark, and keeps the panel screen as PNG. WebAuthn
requires a domain, so the vault pages open as `localhost`.

The passkey step of `run-check.sh` ("passkey requests observed"; only this with
`--ui-fixture-browser-check-only=passkey`) reads `getClientCapabilities()` on the `/passkey` page of `localhost` (a
secure context and a valid RP ID, with no passkeys), and makes the requests a site sends, one at a time: a conditional
request on the sign-in field (the field is clicked after the call), "Sign in with a passkey" (empty `allowCredentials`),
a sign-in that wants only this device, creation (no attachment), and creation on this device. After
those it makes the this-device-only sign-in twice more and moves the page to another site (`127.0.0.1`) and within the
same site (`localhost/passkey?moved`), to check that the window belongs to the panel tab and closes on navigation ("a
passkey dialog is its tab's and closes when the page moves", `passkeyMoves` in `result.json`). The DEBUG host writes its
own windows (title, whether key window, level) to `<output>/host-windows/windows.jsonl`, and a window's text, read
through its own accessibility, to `window-text-N.txt` (Views draws through the compositor, so PNGs come out empty.
Reading accessibility can turn on accessibility for all of Chromium, so at most three times per window). The requests
are withdrawn at the end with an AbortController. A conditional request that opens a window is a failure ("a passkey
autofill request with no passkey opens no window"). The two requests that go to the phone QR first make Chromium ask
macOS for Bluetooth, and macOS asks the person once, in its own window, the first time for each app identifier. So those
two are made only when the QA app's answer has been decided (`CBManager.authorization` is read without asking), and are
skipped otherwise. The step then attaches a CDP virtual authenticator to the panel's
tab with Chromium's own dialog on (`WebAuthn.enable` with `enableUI`), on this device's transport, holding a test
credential for `localhost` and one for another RP ID, as the stand-in for this Mac's Touch ID passkeys (a QA bundle has
no keychain group, so its Touch ID is off). It signs in with `allowCredentials` naming one credential on this device
(`/passkey` `getAllowed`, `window.qa.allow`): the `localhost` one with user verification passing and refused (the
fingerprint), one this Mac does not hold, and the other RP ID's. The list names only the `internal` transport, so
Chromium does not touch Bluetooth (`GetTransportsAllowedByRP`). Results are `devicePasskey` in `result.json`: with the
account's credential on this device the request is signed with no window; with user verification refused it is not
signed and the dialog says "Something went wrong"; with a listed credential this device does not hold, or with this
device's credential being another RP ID's, nothing is signed and the dialog says "No passkeys".

In the accessibility step, the app reads its own panel's accessibility tree directly, without any permission. It uses
the `/a11y` page (landmarks, headings, form controls, lists, tables, images, iframes, positioned buttons, buttons
further down) and the `/large` page (about 18,000 nodes). The tree is kept in `accessibility-dump.json`. The DEBUG host
saves the CEF accessibility values it receives as they are in `<output>/accessibility-raw/`. The unit tests' recorded
fixture (`Tests/NativeHarnessClientTests/Fixtures/cef-accessibility-qa-page.json`) came from here.

`--ui-fixture-browser-check-only=popups` checks real clicks followed by fetch and a one-second timer,
a cross-origin iframe popup, expiration after six seconds (`window.open` returns null), opening a blocked
URL independently without invoking a page replacement of `window.open`, retaining `noopener`, clearing
requests after iframe navigation/removal or renderer termination, allowing and revoking popups across
document navigation, and isolation from another browser profile. Only loopback pages are used. The menu content is rendered offscreen in light and dark mode
as `popups-menu-light.png` and `popups-menu-dark.png`.
