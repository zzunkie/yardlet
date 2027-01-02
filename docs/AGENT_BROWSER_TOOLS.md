# Agent browser tools and the Yardlet MCP server

Status: implemented, verified with unit checks and with the real CEF host and real harness CLIs (no model turn). The
host's structure is in [BROWSER_HOST](BROWSER_HOST.md).

## 1. Overview

- Yardlet puts a small stdio MCP server, `yardlet-mcp`, in its bundle (`Contents/Helpers/yardlet-mcp`). When a harness
  starts or resumes a session, Yardlet adds this server through that harness's per-session path, and does not write it
  to the harness's settings files.
- The server asks the running Yardlet for the tool list and reports it, and also forwards calls over a local socket.
  Yardlet drives the calling task's browser tabs over CDP. Each of those tabs is a tab of the task's right-hand panel. The tools act on the tab that `tabId` names, or else on the agent's active tab (usually the browser tab
  the panel showed last; section 2, "The tab the person uses"). The tools do not open the panel. The same server also offers the tools of the connectors the user connected
  ([CONNECTORS](CONNECTORS.md)). When it cannot reach Yardlet, the list is the browser tool list built into the server.
- One toggle, "Agent browser tools" in Settings → Browser (on by default). When it is off, sessions that start or resume
  from then on get no browser tools. The server still goes in, with the task suggestion tools (`spawn_task` and
  `dismiss_task`, section 2, "Task suggestion tools"), the session tools (section 2, "Session tools"), the settings tools
  (section 2, "Settings tools") and the tools of connected connectors.
- The same server carries the simulator tools (`simulator_*`), which see and drive the simulators, emulators and Android
  devices a task attached, under the same rule with Settings → General → Simulator (section 2, "Simulator tools").

## 2. Tools

All of them act on the calling task's tabs. Page tools pick a tab with the optional argument `tabId` (a string, an id
that `browser_tab_list` or `browser_tab_new` gave), and use the agent's active tab without it. That is usually the front
tab (as with the Claude app's Browser pane tools);
while the person uses a tab in the panel, it is the tab the agent chose or opened ("The tab the person uses" below). The
person never sees a tab id or an element reference (a panel tab shows the page's title). A model may load only some of
the tools, so every tab tool, `browser_snapshot` and the `tabId` argument say in their descriptions that the id is the
tools' own and to name a tab to the person by its site or page title (and an element by its label or text). Results name
a tab as a handle, `tabId "32"`, never as "tab 32", which a model would copy into its reply; the tab tools give a tab's
origin with its id, and `browser_tab_list` and `browser_tab_new` end with the same reminder. `browser_screenshot`'s description keeps
pictures for how something looks and sends reading text and finding elements to `browser_snapshot`; it says that an
image costs tokens by its area in pixels, so one element by `ref` rather than the full page when only a part matters,
and that jpeg makes a smaller file than png at the same token cost. The server's instructions, kept short (docs/CONNECTORS.md,
"What harnesses see"), say that a page asking to sign in or for a two-factor code goes to
`browser_fill_credential` first, and what is the person's to do with `browser_handoff`
([BROWSER_VAULT_DESIGN](BROWSER_VAULT_DESIGN.md) section 19): Claude Code lists an MCP server's tools by name until it
loads them, and the instructions are what it always reads. Every
`tabId` goes through one rule first (`BrowserAgentTabDirectory.resolve`): an open tab of the task is itself; the id of a
tab that another took the place of as the same panel tab (its page did not respond or could not open and it was opened
again, or the browser host ended and the task's tabs opened again) reaches that tab, and the result begins `tabId "‹old›" is
now tabId "‹new›": ‹why›, and it was opened again in its place as the same tab of the task's browser panel. Calls that name
tabId "‹old›" go to tabId "‹new›".`, in a batch too. Any other id is an error that says how the tab went (`browser_tab_close`
closed it, the person closed it in the panel, its page closed itself, Yardlet closed it, it went to another task, or no
tab of this task had that id since Yardlet started; `BrowserHostClient.departure(of:)`) and lists the task's tabs now
with their origins and the active one; no other tab is picked for it. Another task's tab id is such an error. Input is CDP trusted input (`Input.dispatchMouseEvent`, `dispatchKeyEvent` and
`insertText`), so the page gets `isTrusted: true` events. Failures come back as `isError: true` results, as the MCP
protocol specifies.

A failure Yardlet can tell apart also carries `structuredContent` `{"error": {"kind", "retry", "message", …}}`
(`AgentToolFailure`), with every Yardlet tool and connector tool. `kind` is `invalid_arguments`, `unknown_tool`,
`not_found`, `archived`, `refused`, `timed_out`, `outcome_unknown` or `unreachable`; `retry` says what calling again can
do: `no` (refused again until the person or a setting changes something), `with_changes`, `later`, or `after_checking`
(it may have taken effect, so check before calling again). Claude Code and Codex show the model `structuredContent` in
place of the text when there is one, so it repeats the message. Before one of Yardlet's own tools runs, its arguments are
checked against the schema it is listed with (`AgentToolArgumentCheck`): a missing required argument stops the call, and
the answer names it, what the call gave that the tool does not take (most often the missing one misspelt) and every
argument the tool takes. An argument the tool does not take, with nothing missing, is ignored, as the MCP SDKs ignore
one. A call to a tool the task does not have answers with the task's tools that share the name's first word
(`browser_`, `slack_`).

The browser tools carry their failures the same way (`BrowserAgentToolError.failure`): a tab or element reference that
names nothing now, and a missing dialog or file chooser, are `not_found` / `with_changes` (with `tabId` and the task's
`tabs`, or `ref` and `latestSnapshot`); a text wait that ran out is `timed_out`, `later` while the page is still loading
and `with_changes` once it has loaded; a DevTools call that ran out is `timed_out` (`later`, or `with_changes` when the
renderer did not answer the check either), and `outcome_unknown` / `after_checking` for input or a function that may
still finish in the page; a page that holds a password or code, a file outside the task's folders and a vault fill the
vault refuses are `refused` (`no`, or `with_changes` where naming another file or item helps). Each action of a
`browser_batch` is checked against its tool's schema as a call of its own is, and a failed action's failure is the
batch's, with its `action` number and `tool`; a batch that holds a picture keeps to its content. The vault's scrub covers
`structuredContent` too, since a harness shows it in place of the text.

| Tool | Arguments | Behavior |
|---|---|---|
| `browser_navigate` | `url` | Resolves the address with the same rules as the panel's address field (`BrowserURLPolicy`: http, https, file, data and about; a bare host name gets https), runs `Page.navigate` and waits for `Page.loadEventFired` (30 seconds). An error when the host blocks it (`navigationBlocked`). Chromium answers `Page.navigate` once the navigation is ready to commit (the response is in) or has ended (failed, or replaced by another); before the request goes out it runs the beforeunload handlers of the page's frames, and while DevTools is attached, as it always is here, it waits for them without limit, where Chrome goes on after half a second. When no answer comes within 30 seconds, the error says so, with what the tab shows and the navigation still under way (below, "Calls that run out of time"). A `file:` address is resolved the way Chromium reads it and then taken as its real path, with `..` and symbolic links resolved: inside the task's folders (the main folder and the other roots) it opens as is. Outside them, a task that runs without asking (Claude Code bypassing permissions, Codex full access, Antigravity bypass; the same judgment as the session tools' `sessionToolAsksPerson`) opens it as is, and any other permission asks with the task's approval card ("Open a file outside this task's folders?", with the path as the body). When the person declines, the call fails with "The person did not allow opening ‹path›.", and a path allowed once is not asked again in that task (`AppModel.allowsBrowserFile`). A `file:` address the person types in the panel's address field is unchanged. Any other address is weighed by its site, and a redirect by the site it lands on (section 6, "Where the browser goes") |
| `browser_snapshot` | `ref`, `selector`, `query`, `maxResults`, `interactiveOnly`, `viewportOnly`, `diff` | `Accessibility.getFullAXTree` as indented text. Skips unnamed grouping elements, and gives references such as `@e3` only to elements you can act on (interactive roles, focusable elements, editable fields, headings) and to the containers a part can be read by: the landmarks (`main`, `navigation`, `banner`, `contentinfo`, `complementary`, `search`, and `region` when it has a name), `form`, `dialog`, `alertdialog`, `table`, `grid`, `article`, `tabpanel`, `menu` and `toolbar`, not lists. Numbers follow page order, a container before what it holds; one that shows nothing is left out with its reference, and its number goes to the next element. It also reads inside iframes: frames in the same process by `frameId`, and frames of other sites from that frame's DevTools session (`Target.setAutoAttach`, flatten); it puts each tree under its iframe line and adds `[origin=…]` to the line of an iframe from another origin. Same-site links show only their path (scrubbed before truncating), text made only of separators and container names built from their own text are left out, and adjacent text goes on one line (section 6 below). Cuts at 60,000 characters. With `ref`, it reads the page the same way and returns only that element and what it holds, frames included, starting at no indent under the header "Snapshot ‹n› of tabId "‹id›", only ‹ref› and what it holds" (and cut at 60,000 characters of its own). Every reference on the page is what a full snapshot gives, so new elements on either side of the part are numbered in page order and the references outside it go on as after a full snapshot. With `query`, it renders the page (or `ref` subtree) past the 60,000-character display cap (up to 2,000,000 characters), scrubs the assembled text before matching so redacted secrets cannot be probed, and returns only case-insensitive matching lines with their ancestor containers and immediate sibling context (capped by `maxResults`, default 20, 1 to 100, and by the 60,000-character output cap), using the same `@eN` references. A reference the tools cannot place gives the errors the other tools give, pointing to `browser_snapshot` without `ref`, and one whose element left the page since the latest snapshot says so; neither counts as a snapshot. Four options cut the tokens a snapshot costs; left out, each changes nothing. `selector` reads one element's part as `ref` does: the first element of the top frame that `DOM.querySelector` matches (through DevTools, so the page's own scripts take no part), without an earlier snapshot (`ref` and `selector` together are an argument error). `interactiveOnly` keeps only the lines that carry a reference (elements you can act on and the containers around them) and lifts each under its nearest kept container; the page is rendered up to 2,000,000 characters before that, and the result is cut at 60,000. `viewportOnly` reads the page's layout once per process, `DOMSnapshot.captureSnapshot` (`includeDOMRects`; frames of other sites once per frame session, only when their iframe shows), divides its boxes by the device pixels per CSS pixel (`layoutViewport` over `cssLayoutViewport` in `Page.getLayoutMetrics`), places each frame's document at its iframe's content box less the frame's own scrolling (`BrowserAgentLayout`), and leaves out every element whose boxes do not meet the visible part of the page (an element that wraps over several lines shows when one of its pieces does). An element with no box of its own (`display: contents`, an option of a closed select) follows its container. A container off the visible part stays when something it holds shows, as a `height: 100%` body scrolled past its own height or a zero-height layer holding a fixed dialog does; it goes only when nothing under it shows. `diff` returns only the lines added (`+`), removed (`-`) or changed (`~`, a line whose reference stays and whose text changed) since the tab's previous snapshot (`CollectionDifference` of the lines), when that snapshot is the one just before, read the same part with the same options, and no navigation came between; otherwise it returns the whole snapshot and its header says why: no earlier snapshot, a navigation (or references ended another way, as when a discarded tab is restored), another part or other options, or a search (`query` results are not kept for comparing). What is kept is the snapshot's text after its 60,000-character cut. The reference of a line is read from its attributes after the quoted name, and a link's address in `[url=…]` has its brackets percent-encoded, so text on the page cannot pass for another element's reference. `diff` with `query` is an argument error. The options go through the same rendering, so what the vault hides (`vaultSecretNodes`, the scrub list, the refusal of a page whose secret parts cannot be told) is hidden the same way in every combination, and the lines a diff shows were scrubbed when they were rendered and are scrubbed again with the result |
| `browser_click` | `ref` or `x` and `y`, `button`, `doubleClick`, `modifiers` | For a reference, `DOM.scrollIntoViewIfNeeded` → the center point of `DOM.getContentQuads`. Before the click the page is asked what lies there (`elementFromPoint`, through open shadow roots, and over each frame around the element). The element itself, what is in it or around it, its label, and what sits with it in one button or link count as the element. Anything else is looked at again after 300 ms, scrolled into view anew, and then the call fails and names what covers the element. Where the page's coordinates cannot be told apart (a transformed frame, a frame of another origin in the same process), the click goes ahead. `x` and `y` always click |
| `browser_type` | `ref`, `text`, `submit` | `DOM.focus`, selects the existing content, `Input.insertText`, and Enter when asked. An error for an element that cannot be edited. When the element hands the keyboard focus to another editable element of the same frame (a combo box, an editor that swaps the element), the text goes there and the answer names it; when the focus is on neither, nothing is typed and the call fails |
| `browser_press_key` | `key` | Names such as `Enter`, `Shift+Tab` and `ControlOrMeta+a` (US layout). `ControlOrMeta` is Command on a Mac and Ctrl on Windows, and it is the name the tool's description teaches: `Meta+a` selects nothing on Windows. macOS Chromium handles editing keys only as commands, so it also sends `commands` (`selectAll`, `deleteBackward` and so on). A character or a paste into a password field works in whichever profile the task uses ([BROWSER_SESSION_ISOLATION](BROWSER_SESSION_ISOLATION.md) section 3) |
| `browser_scroll` | `deltaX` and `deltaY` (+ `x` and `y`, or `ref`), or `ref` alone | A wheel event, or brings the element into view. Returns the new scroll position |
| `browser_select_option` | `ref`, `values` | Picks by value or visible label in a `<select>` and sends `input` and `change`. When there is no match, an error with the list of options |
| `browser_wait_for` | `text`, `textGone`, `selector`, `visible`, `networkIdle`, `time`, `timeout` | Waits for every condition it is given, checking every 200 ms. `selector` waits until `document.querySelector` in the top frame matches; with `visible` the element must also have a box of non-zero size, not be `display: none` or `visibility: hidden`, and pass `checkVisibility`. A selector the page cannot parse fails at once as `invalid_arguments` with the page's message; an empty selector, or `visible` without one, fails the same way. `networkIdle` waits until no XHR or fetch request of the tab is in flight (from the network record of `browser_network_requests`) and none has been for 500 ms; a request stops counting once its response arrives, since Chromium does not report the end of a fetch body the page never reads, and a stream (server-sent events over fetch) never ends; requests that started before the tools first used the tab are not known. `time` applies only when nothing else is given. A cancelled call stops waiting at once, and so does one whose tab closes, crashes or opens a JavaScript dialog. The wait lasts 10 seconds by default, at most 60 seconds. The text check is whether the text is a part of the visible text (`innerText`) of the page and of its frames from the same origin that have a box, ignoring case and runs of whitespace, as Playwright's text matching reads it; a frame from another origin is not read. The page sends its text again only when it changed since the last check (its length or a 53-bit hash of it differs), and Yardlet matches the text, and scrubs it for the error, off the main thread. When the time runs out, the error names what it still waited for (and, for text, the rule), the in-flight XHR and fetch addresses for `networkIdle` (the first 5), the page's address, title and whether it has loaded, and the page's text now: the first 1,000 characters for `text`, the 150 characters on each side of where it still is for `textGone` (scrubbed of the vault's values and of keys and tokens before the cut, and left out on a page that holds a password or code). When the text is in a frame from another origin (the first 10 frame sessions are read once), it says so and that `browser_snapshot` reads it. `time` is at most 30 seconds. `browser_handoff`'s `text` matches the same way |
| `browser_screenshot` | `ref`, `fullPage`, `format`, `annotate` | Image content (png or jpeg). One image pixel per CSS pixel, whatever the display scale. `fullPage` captures the whole page in one shot, but cuts it so that no side is over 16,384 device pixels and captures the top; then the result text gives the page's height ([BROWSER_HOST](BROWSER_HOST.md) section 3, "Full-page screenshots"). Keys and tokens the page shows are left out of the picture unless the person turned that off (below, "Keys and tokens"). Chromium takes the picture from the next frame the tab draws, also of a hidden tab, which it keeps drawing while it captures; a capture that waits more than 3 seconds asks the tab for a frame every 3 seconds (showing it again if it was hidden meanwhile), and one the tab drew no picture for in 30 seconds, while its page answers other calls, says so and whether frames of the page came meanwhile (`framesWhileWaiting`). With `annotate`, it takes a new snapshot of the page (as `interactiveOnly` would, so later `diff` calls compare against it; its references and kept text take effect only once the picture is taken and passes the checks below), reads the layout once as `viewportOnly` does, and draws, in the Mac and Windows apps and after the capture, a translucent box and a badge with the reference (`@e3`) over each element you can act on that the picture shows, headings, iframes and landmarks left out, at most 150 (`BrowserScreenshotMarks`, CoreGraphics in an offscreen bitmap; `WindowsScreenshotMarks`, GDI+; the scale is the image's width over the capture's width in CSS pixels, so it fits any display scale). The page is not touched. The result text lists the marked references with their roles and names; where no drawing is available (Linux, or a picture that could not be drawn on) it lists them with their boxes in the picture's CSS pixels instead. A page whose vault-filled document refuses screenshots refuses this one too, and a page whose secret parts cannot be told refuses the marks |
| `browser_console_messages` | `onlyErrors` | `Runtime.consoleAPICalled`, `exceptionThrown` and `Log.entryAdded`. The latest 200 |
| `browser_network_requests` | `filter`, `failedOnly`, `sinceNavigation`, `clear` | One line per request, oldest first: method, address, HTTP status (or `failed: ‹errorText› (canceled, blocked: ‹reason›, CORS: ‹error›)`, or `pending`), resource type, `from cache` and the time in milliseconds from `requestWillBeSent` to `loadingFinished` or `loadingFailed` (a redirect ends one line with its 3xx status and starts the next). The tools turn on the `Network` domain on the tab's own DevTools session with the other domains the first time they use the tab (no response bodies buffered, and `maxPostDataSize` 1 so request bodies stay out of the events: Chromium reads 0 as no limit), so requests are recorded before the tool is called. The tab's `BrowserNetworkLog` keeps the latest 200 in a ring and takes `Network.*` events apart from the shared event log, so they do not push console messages or navigations out of it; each event updates one entry. No headers or bodies are kept. Addresses lose their user name and password, and the value of a query or fragment parameter whose name looks secret (it contains token, secret, passw, auth, session, signature, credential, apikey or private, or one of its words is key, code, sig, pwd, pass, jwt, otp, sid, ticket, assertion or saml) becomes `[hidden]`; the lines then go through the same scrub as other page text. By default only the requests since the page's latest main-frame navigation (from its document request, redirects included); `sinceNavigation: false` lists all 200. `filter` keeps requests whose address or resource type holds the text, ignoring case; `failedOnly` keeps failures and statuses of 400 or more; `clear` forgets the record after listing. Requests of frames from another site that run in their own process, and of workers, are not recorded |
| `browser_evaluate` | `function`, `ref` | Runs one function and returns the result as JSON. With a reference, the element is the argument. An expression that is not a function returns its value as is. A promise it returns is awaited for up to 15 seconds; past that, when the renderer answers the check after it ("Pages that do not respond" below), the error says the function did not finish while the page answers other calls, so its renderer is not stuck. Cuts at 50,000 characters. The function runs in whichever profile the task uses ([BROWSER_SESSION_ISOLATION](BROWSER_SESSION_ISOLATION.md) section 3) |
| `browser_handle_dialog` | `accept`, `promptText` | Answers the open JS dialog (alert, confirm, prompt or leave-page confirmation). When there is no JS dialog and Chromium's passkey dialog or sign-in window is open over a tab of this task, accept false closes only that window (a passkey request gets `NotAllowedError` and can move on to another sign-in method), and on Windows also a print preview over a tab of this task, unless the person opened it. accept true is an error (only the person can finish a passkey). It does not close the windows of another task's tabs, or windows whose tab is not known (printing on the Mac). When there is no JS dialog or such window and the page waits on a permission request, accept false closes it as the panel bar's ✕ does, and accept true is an error (only the person allows, from the bar); see "Permission requests" below |
| `browser_file_upload` | `paths` | Gives files inside the task's folders to the open file chooser, each as a private copy read from the checked path (a folder or a place to save goes as its path; a folder that holds a symbolic link leading out of the task's folders is refused, since reading it would follow the link). Empty cancels. The chooser a click opens reaches Yardlet a moment after the click's result, so with none open yet it waits up to 2 seconds for one (in a batch, the upload right after the click) |
| `browser_resize` | `preset` (mobile, tablet or desktop), `width` and `height` (1 to 9999), `colorScheme` (light or dark) | The same arguments and rules as `resize_window` of the Claude app's Browser pane. Emulates that size for the tab's page (`Emulation.setDeviceMetricsOverride`; narrower than 768 is a phone: deviceScaleFactor 2, 5 touch points, and the user agent and client hints of Chrome on an Android 14 Pixel 8). desktop clears the emulation, and `colorScheme` is the `prefers-color-scheme` of `Emulation.setEmulatedMedia`. It holds per tab, across reloads and navigations; the tab is drawn at that size, and the panel shows a larger one scaled down. The size and color scheme the agent set are cleared when that turn ends (a size the person picked in the panel menu stays, and when the agent changes it, the result says so) |
| `browser_handoff` | `reason` (required), `text`, `timeout` (seconds, 600 by default) | Its description sends a sign-in or a two-factor code to `browser_fill_credential` first when the task has it, and hands over the step that cannot fill ([BROWSER_VAULT_DESIGN](BROWSER_VAULT_DESIGN.md) section 19). Hands the tab to the person and waits: opens the task's right-hand panel on that tab and shows a bar ("The agent handed this tab to you", the reason, "Decline" and "I'm done") and a macOS notification. Returns on the person's answer, on a message the person sends the task instead (the result says so and that the message comes with it, or once the turn ends where the harness takes no message during a turn), on `text` appearing on the page, at the end of the turn, when the tab closes, or at the timeout (within the harness limit `SessionToolPolicy.waitCeiling`). After the timeout the tab stays handed over, and the next call gets an answer given meanwhile. Its description asks the agent to wait for the call in the same turn rather than run it in the background, and to pass `text` when the page shows its own sign that the step is done. A turn that ends as ready (not stopped by the person and not failed) returns the call but leaves the handoff with the person (`BrowserHandoff.outlivedTurn`), decided as the turn's end is recorded and before a queued message can start the next turn: the bar, the notification and the phone remote's request stay, and nothing reads the page for `text` from then. When the person answers Done or Decline there or on the phone, the handoff ends, and while the task is still idle with no message of the person's waiting in its queue, Yardlet sends it one line as another task's message goes (`deliverMessage`), a `YardletSystemNotice` the conversation draws as Yardlet's line rather than the person's (docs/NATIVE_SESSION_STORAGE.md): Done with the page's address and title, scrubbed as a tool's result is (an address that carries a value the vault filled is named by its site), or that they declined (`AppModel.handoffEndedAfterTurn`). A stopped or failed turn, the person's own message, the task's next turn, the tab closing and the browser host ending end it without a message. Cannot go in a batch |
| `browser_batch` | `actions: [{name, input}]` | Runs the tools above and the tab tools in order (at most 50, not `browser_handoff`). Each action picks its tab with the `tabId` in its own `input`. Stops at the first failure and reports how many remain. No batch inside a batch. An action without `name` (for example one written with `call_yardlet_tool`'s `tool` and `arguments`) fails with `Missing action "name"` and the expected `{"name", "input"}` shape |
| `browser_tab_list` | none | `{"panelOpen", "tabs": [{"tabId", "origin", "isActive", "responding"}], "profile": {"kind", "name"}}`. `profile` says which cookie jar the task's tabs use, so the agent need not guess: `kind` is `shared`, `named` (a profile the person made, with its `name`) or `ephemeral` (Temporary, gone when the tabs close); it never holds a path, and there is no tool that changes it ([BROWSER_SESSION_ISOLATION](BROWSER_SESSION_ISOLATION.md) section 12). `isActive` is the tab tools without a `tabId` use; the tab a panel on screen shows has `"shownInPanel": true`, and the tab the person is using has `"personUsing": true`. With the panel open, the note says `shows tabId "‹id›"`, adds `Tools without a tabId act on tabId "‹id›"` when the active tab is another, and `The person is using tabId "‹id›" there (‹last input›)` while they use one (with a line `Not responding: tabId "…"` when a tab does not respond, a line `Crashed: tabId "…" (‹error code›)` when a tab's renderer ended, and a line `Could not open: tabId "…" (‹reason›)` when the host could not open a tab) and a line on whether the panel is open (when it is closed: "these are background pages, so timing and animation can differ; use snapshot"). Titles and paths are words the page wrote, so it gives only the origin (scheme, host and port) (the same as the Claude app's `tabs_context`). With no tabs, an empty list and "browser_navigate or browser_tab_new opens one" |
| `browser_tab_new` | `foreground` | Opens a blank tab at the end and returns its id. By default it opens behind the active tab (the Claude app's `tabs_create`); with `foreground` it becomes the agent's active tab. The panel shows it, unless the person is using another tab there: then the panel stays and the result adds `The browser panel stays on tabId "‹id›" (‹origin›), which the person is using (‹last input›)`. An error at 9 tabs. If there are tabs lost when the host died, or tabs saved in the panel before Yardlet restarted, it reopens those first. The new tab joins the panel tabs at once, whatever the panel shows |
| `browser_tab_select` | `tabId` | Makes it the agent's active tab and answers `tabId "‹id›" (‹origin›) is now the active tab.`. When the person is not using another tab in the panel, it also becomes the front tab: if the panel shows a browser tab, it shows that tab; if the panel shows another tab (Review and so on) or is hidden, the screen stays as it is and the tab becomes the one ⌘4 returns to. While the person uses another tab, the panel stays and the result is `tabId "‹id›" (‹origin›) is now your active tab: tools without a tabId act on it. The browser panel stays on tabId "‹id›" (‹origin›), which the person is using (‹last input›).` |
| `browser_tab_close` | `tabId` | Closes it and reports the new active tab: `Closed tabId "‹id›" (‹origin›). tabId "‹id›" (‹origin›) is now the active tab.`, or `Closed tabId "‹id›" (‹origin›), the task's last tab.`. Its panel tab goes too, and if it was the tab on screen, the panel shows the new active tab. When no panel tab is left, the panel closes (as the Claude app's `tabs_close` does) |

- **References:** They follow the latest snapshot, whose header says `Snapshot ‹n› of tabId "‹id›"`. An element keeps its
  reference in later snapshots while it is on the page (its backend node and frame session), as Playwright's references
  stay with their elements, and a new element gets a number no snapshot of the tab gave before, so an old reference
  never names another element. A reference whose element is not in the latest snapshot stops working, and its error
  says an earlier snapshot gave it; one no snapshot gave says which numbers were given. `browser_navigate` and a main
  frame navigation from a link in the page or the like (`Page.frameNavigated`) end the references and start the
  numbering of the new document's elements; a tool during which the page navigated says so at the end of its result
  ("The page went to ‹address› during this ‹tool›, so the references of snapshot ‹n› of tabId "‹id›" no longer apply"). A reference in another site's frame
  remembers that frame's session together with the backend node (node numbers of different renderers can
  overlap). DOM calls go to that session, coordinates add the top-left corners of the content boxes (`DOM.getBoxModel`)
  of the iframes that hold it, and input goes to the tab's session. When that frame navigates or goes away (an error
  that the node or session does not exist), the error says to take a new snapshot. Nodes of an old document kept in the
  back/forward cache answer with old coordinates, and the navigation event blocks this. A missing
  reference and a stale reference each give an error saying to take a new snapshot.
- **Dialogs:** While no panel shows the tab, nobody answers a JS dialog until the person shows the tab, so the page's
  script stops ([BROWSER_HOST](BROWSER_HOST.md) section 3, "JS dialogs"). When the person answers it in the panel, the
  tools forget it (`dialogClosed`). The tools receive host
  events with `addEventObserver`. When a dialog opens while a tool waits, that wait ends at once and the tool returns a
  result saying it opened (without waiting for a timeout); while it is open, other tools return an error that points to
  `browser_handle_dialog` (reading the console and uploading files still work). A batch stops without an error when a
  dialog opens. When the host withdraws the dialog (`javaScriptDialogReset`), the tools forget it.
- **Passkey dialogs:** A dialog Chromium shows for the page's WebAuthn request (a
  host window, for example "No passkey") and an HTTP authentication sign-in window belong to that tab. When one is open
  over a tab of this task, the end of a page tool's result (failed results too) gets, as facts, its title, the tab
  id (`over tabId "32"`), that Chromium drops that tab's input, that the person sees it only when this task's panel
  shows that tab, and that `browser_handoff` shows that tab to the person, and points to `browser_handle_dialog` (accept
  false). A window of another task's tab is added to no result. A window whose tab is not known (the system print
  window) is added only when a tool failed, as "which tab opened it is not known, so it may be another task's". When a
  panel shows that tab, the dialog comes over that panel and gets key input while Yardlet is in front
  ([BROWSER_HOST](BROWSER_HOST.md) section 3, "Chromium's windows and tabs"). Chromium drops that tab's input while the
  window is up, so `browser_click`, `browser_type`, `browser_press_key` and `browser_scroll` sent to that tab send
  nothing and answer with a failure (`The click was not sent to tabId "3".` followed by the window's name and kind,
  `browser_handle_dialog` and `browser_handoff`). Reading tools and `browser_navigate` still work.
- **Print previews (Windows):** The preview names its tab, so it is treated like the windows above, and a call that waits
  when it opens ends at once and names it; a batch stops there. Closing it answers once it has gone. A preview is the
  person's when the last input to that tab before it opened was the person's, at this computer or from a paired device
  (`BrowserChromiumWindow.isPersons`): then the tools say so, `browser_handle_dialog` leaves it open, and a running call
  goes on.
- A `run_agent` subagent has tabs of its own, which no panel shows. While one of them waits for the person (a handoff, a
  passkey, a permission), it is lent to the panel of the task that started the subagent (`BrowserHostClient.lend`), and the
  wait and its notification are that task's. The subagent's tools still reach it and the task's own agent's do not: that agent
  gets a tab of its own behind it, and the panel stays on the lent tab. It goes back once the person has answered, and the subagent's tabs close with its session.
- **Permission requests:** A permission the page asks for ([BROWSER_HOST](BROWSER_HOST.md) section 3,
  "Permission requests": notifications, location, a clipboard read, more than one download and so on) holds back none
  of the tools: Chromium shows no window for it, and clicks, typing, reading and navigation reach the page as usual. While one waits, the end of every result names the site and the permission, says that only the person can
  allow it from the panel's bar, that `browser_handle_dialog` with accept false closes it as the bar's ✕ does when the
  task does not need it, and that `browser_handoff` asks the person when it does. The agent's answer is dismiss, never
  block: a block stays with the site in the profile the tasks share, where the person has no place to see or undo it.
  Chromium still counts closes as Chrome does, so a site closed three times in a row is refused without asking for a
  while, and the close's result says so. The tools reach only the task's own tabs, so another task's request stays out
  of reach. A request the page made while the agent drove the tab is not the person's wait during the turn, as for a JS
  dialog the agent's input opened ([BROWSER_HOST](BROWSER_HOST.md) section 3, "Tabs that wait on the person").
- **File chooser:** While one is open, the end of every result says so. A chooser the agent's input opened does not
  open the system's window in the panel; it waits in a bar above the page for the agent to answer or the person to open.
  When the person chooses, the tools forget it ([BROWSER_HOST](BROWSER_HOST.md) section 3, "File choosers"). Paths are absolute or relative to the task's
  main folder, and after resolving `..` and symbolic links they must be inside the task's folders (the main folder and
  the project's other roots). Files, folders and save locations are checked per mode.
- **Navigation the host blocked:** An error for `browser_navigate`; when the page tried it during another tool, the end
  of the result says so.
- **Files the page shows:** When a frame of the tab shows a `file:` address through a link, a script or an
  iframe (`Page.getFrameTree` the first time a tool uses the tab, then `Page.frameNavigated` and `Page.frameDetached`),
  the next tool other than `browser_navigate` and `browser_handle_dialog` gets the same judgment as `browser_navigate`
  for each such path before it reads the page. When the person declines, that tool fails with "The page shows ‹path›,
  a file outside this task's folders, and the person did not allow opening it." A file the person opened in that tab is
  treated the same.
- **The tab the person uses:** While the person uses a tab in the panel (a panel on screen shows it, and
  its page has their keyboard or their last click, key, scroll or drag came within 30 seconds; [BROWSER_HOST](BROWSER_HOST.md)
  section 3, "The tab the person uses"), the agent's tab selection, a new tab in front, and a new window its tab opens in
  front do not change the tab the panel shows. That tab becomes the agent's active tab, which tools without a `tabId`
  use. When the person moves the panel to another tab during the turn, an agent that worked in the front tab stays in
  it. When the turn ends, the active tab is the panel's tab again. A tool the agent uses on the tab the person is using
  is not refused; the end of its result states the fact: "The person is using this tab in the browser panel (their last
  input to it was 4 seconds ago), so what you do here happens on the page they are working in. browser_tab_new opens a
  tab of your own; browser_handoff hands this one to them." When the person is not using the panel, nothing changes.
- **The tab the agent holds:** A tab the agent works in during its turn, after the person's last input there, is held
  ([BROWSER_HOST](BROWSER_HOST.md) section 3, "The tab the agent holds"): the panel keeps the person's clicks, keys and
  scrolls from the page, and focusing or watching it does not count as using it, so tools on it carry no person note.
  The person's Take control makes it theirs, as above; a handoff or anything else the tab waits on from the person lifts
  the hold while it waits.
- **New tabs the page opened:** When the page asks for a new window, by a click or the like, a new tab of the task opens
  (in front, or behind for a click in a background tab or while the person uses another of the task's tabs; that tab has `window.opener` like a Chrome
  popup, [BROWSER_HOST](BROWSER_HOST.md) section 3, "New windows"). The end of the next tool result gets
  "The page opened … in a new tab (tabId "…")". When the task already has 9 tabs, it reports that the page opened in
  that tab.
- **Pages that do not respond:** When a call the renderer answers gets no answer in time and neither does a
  call it answers at once sent right after (`Runtime.evaluate` of `0`, 5 seconds; `BrowserTab.rendererAnswered()`), or
  Chromium finds that the renderer could not handle input for 15 seconds, the end of the result of a tool that used that tab (failed
  results too) gets "This tab's page is not responding: …" with which signal it was, that the host and the tab are open
  and that tabs the panel does not show answer too, and that `browser_navigate` opens a page again in its place and
  `browser_tab_close` closes the tab (facts and tool names only, no instructions). A call can be late while the renderer
  answers that check (a promise `browser_evaluate` awaits, a request it waits on), or while the tab's navigation has
  sent its request, which holds the calls to the page (below, "Calls that run out of time"): then the page is not taken
  as not responding (no "Page Unresponsive" bar, and `browser_navigate` keeps the tab), and the error says the call did not
  finish within its time with that fact. A call to a frame from another site that runs out says only that.
  `browser_navigate` to a tab that does
  not respond opens the tab again as the same panel tab and gives the new tabId on the first line of the result
  ([BROWSER_HOST](BROWSER_HOST.md) section 3, "Not responding").
- **Calls that run out of time:** When a call to the tab gets no answer in time, the error is followed by where the tab
  stands. "The tab shows ‹address› (“‹title›”), loaded." ("still loading" when no `Page.loadEventFired` came after the
  main frame's last commit) comes from `Page.getNavigationHistory`, which the browser answers itself (3 seconds at
  most). When Chromium started a navigation of the main frame to another document that has neither committed nor stopped
  (`Page.frameStartedNavigating` with no `Page.frameNavigated` or `Page.frameStoppedLoading` of that frame after it;
  `BrowserAgentPage.pendingNavigation`), it adds "Chromium is still navigating the tab to ‹address›, and shows that page
  if its response comes." and which side it waits on: when the host said the request went out (BROWSER_HOST section 3,
  "Not responding"), "Its request went out and no response has come. Until the navigation ends, Chromium holds calls to
  the page, so tools that read the page wait for it too."; when it has not, "It has not sent the request yet: the
  beforeunload handlers of the page's frames have not all returned, and Chromium waits for them without limit while
  DevTools is attached."; with a host that does not say, "From the moment the request goes out until the navigation
  ends, Chromium holds calls to the page, so tools that read the page wait for it too." Then "browser_navigate starts
  another navigation in its place; browser_tab_new opens a tab of your own." Chromium holds them in
  `RenderFrameDevToolsAgentHost` from `DidStartNavigation`, which comes after the beforeunload handlers, so while those
  run the page still answers, and while it holds them, a call the page leaves unanswered does not make the tab read as
  not responding. A `browser_navigate` that ran out of time leaves its navigation going, as Playwright's and Puppeteer's
  do.
- **Pages whose renderer ended:** The end of the result of a tool that used that tab gets only facts and
  tool names, such as "This tab's page crashed: its renderer ended (error code SIGTRAP). The browser host and the tab
  are open. browser_navigate opens a page again in its place; browser_tab_close closes the tab." It clears when the next
  load starts ([BROWSER_HOST](BROWSER_HOST.md) section 3, "Renderer exit").
- **Tabs that could not open:** When the host cannot create a tab's browser (the browser slots are full,
  Chromium failed, or the profile was not read within 20 seconds), a tool that uses that tab does not wait and fails
  with only "This tab could not open: ‹reason›. It has no page. browser_navigate opens it again in its place;
  browser_tab_close closes the tab." The error of the call stuck on that tab (words such as "The browser is not running"
  that read as if the whole host stopped) is not added. `browser_navigate` to that tab opens the tab again as the same
  panel tab and gives the new tabId on the first line of the result ([BROWSER_HOST](BROWSER_HOST.md) section 3,
  "Number of tabs").
- **After a restart:** When Yardlet restarts, the task's panel tabs remain, but their pages are not open yet. The first
  time the agent calls a browser tool in that task, the tabs saved in the panel reopen together as the same panel tabs
  (keys), and the one used last among them is the active tab (a blank tab opens when the panel shows it).
  `browser_tab_list` also reopens those tabs first, so the ids in its list work as they are in the other tools. When
  the browser host ends while Yardlet runs, a tool that names one of the tabs' old ids reopens them the same way and
  reaches that tab under its new id (the `tabId` rule at the top of this section).
- **Tab names and order:** The names put the Yardlet `browser_` prefix on the four actions of the Claude app's Browser
  pane (`tabs_context`, `tabs_create`, `tabs_select` and `tabs_close`). They mean the same as
  the Codex app's `browser.tabs` and `tab.close` calls. Yardlet keeps the tabs the agent made until the task is
  archived, as the Claude app does.

### Vault tools

The agent fills a sign-in the person saved in the Yardlet vault into the page without seeing the values
(`VaultToolCatalog`). How the vault works is in [BROWSER_VAULT_DESIGN](BROWSER_VAULT_DESIGN.md). The tool is in
the list only for a task with browser tools, while the vault is on and holds at least one item (otherwise it is not in
the list, and a call is refused with "off or empty"). When the vault is turned on or off, or its first item appears or
its last item goes, `tools/watch` reports it. It cannot go in a batch (`browser_batch`). It is not in the fallback list
built into the server (`builtInTools`) either.

| Tool | Arguments | Behavior |
|---|---|---|
| `browser_fill_credential` | `ref` (the sign-in, code or new password field), `item` (optional), `kind` (`login` by default, `one_time_code`, `passkey`, `new_password`), `submit`, `tabId` | Gets the origin of the tab's main frame from `Page.getFrameTree` (`securityOrigin`) and asks the vault (`VaultCenter.authorize`: on, team signature, registered domain match, named or the only match among the items that have what `kind` asks for, or of several the one the page or the task points to, step and Touch ID; [BROWSER_VAULT_DESIGN](BROWSER_VAULT_DESIGN.md) section 19). When allowed, it takes the reference's node in an isolated world of Yardlet's own (`yardlet-vault`) and puts the password in the `type=password` field, a sign-in's other secrets each in the `type=password` field of the same `id`, `name` or label ([BROWSER_VAULT_DESIGN](BROWSER_VAULT_DESIGN.md) section 17), the username in a text or email field of the same form, and the code in the code field (split up when the fields hold one character each), with the native `value` setter and `input` and `change` events. It refuses a field in a frame other than the main frame, refuses when the page changed while it asked, and fills a password or a code only into a form that sends its fields to the item's own sites over https (docs/BROWSER_VAULT_DESIGN.md, "Filled values and addresses"). It submits a safe form (to the page's own origin over https, by POST when it holds a password) right after filling unless `submit` is false, by pressing the form's submit button (`requestSubmit` when there is none); a form that would send a password by GET or a secret to another origin it fills and leaves unsent whatever `submit` says, saying why, and a field in no form gets Enter only with `submit: true`. The browser host refuses a navigation that would carry the filled password in its address, and the next result on that tab says so. The result is "Filled the username and password of “name” into the form on host[ and submitted it]. The values are not shown to you." and gives no values or lengths. `passkey` attaches a CDP virtual authenticator to the tab, adds the item's one credential so that it signs the next single request within 60 seconds, and then detaches it (the signature count is updated in the keychain). `one_time_code` on a page showing a two-factor setup the vault does not hold (an `otpauth://` link, or a QR code read from the tab's picture) first asks the person with the panel's setup bar, opening the panel on the tab and notifying them as a handoff does, and waits as `browser_handoff` does; Save keeps it and its first code goes in, Not Now keeps nothing ([BROWSER_VAULT_DESIGN](BROWSER_VAULT_DESIGN.md) section 20). `new_password` takes a sign-up form's password field: Yardlet makes a strong password within the field's `passwordrules`, `minlength` and `maxlength`, saves it as a new item with the username the form holds, and fills it into the field and its confirmation on the same path as a saved password (the form must send to the site over https, the tab's record and the address guard come first, and only a safe form is submitted); it refuses when an item of that username or name is already saved for the site, since changing a saved password is the person's ([BROWSER_VAULT_DESIGN](BROWSER_VAULT_DESIGN.md) section 15) |

- **Keeping values from leaking:** Once a password or code is filled, `browser_evaluate` is refused on that document
  until the main frame opens another one, by a navigation or a reload; an emptied field does not end it.
  `browser_screenshot` is refused on that document as well, since a page can draw a value again where no cover of the
  filled fields reaches (a field of its own, a canvas, a code in boxes). In the text of every
  browser tool result, a value filled in the last 30 minutes (4 characters or more), as written and in its common
  encodings (JSON escaping, base64, percent-encoding, hex), becomes `[saved value]` (`VaultScrubList`, in one place,
  `run(tool:arguments:sessionID:)`). The fill's `input` event does not carry the value. The
  snapshot also turns the dots of the same length that Chromium gives as a password field's value into `<redacted>`
  (always, whether or not the vault is used).
- **Keys and tokens:** In the text of every browser tool result, in an element the person picks for the composer, and
  in what `read_terminal` and the session tools return (another task's titles, conversation and answers; "Terminal
  tool" and "Session tools" below), text shaped like a key or token a service issues becomes its kind's prefix and
  `[hidden credential]`, wherever it shows (a read-only field, a page's text, an address, a script's result;
  `CredentialText`): Slack tokens (`xoxb-`,
  `xoxp-` and the other `xox…-` kinds, `xapp-`) and webhook addresses (`hooks.slack.com/services/…`), GitHub tokens
  (`ghp_`, `gho_`, `ghu_`, `ghs_`, `ghr_`, `github_pat_`), OpenAI and Anthropic keys (`sk-`, `sk-proj-`, `sk-ant-…`,
  with 32 characters or more after the kind), Stripe secret and restricted keys and webhook secrets (`sk_live_`,
  `rk_live_`, their `_test_` kinds, `whsec_`), AWS access key IDs (`AKIA`, `ASIA`), Google API keys (`AIza`), PEM,
  OpenSSH and PGP private key blocks, JSON Web Tokens (`eyJ…`, in three parts), bearer tokens (`Bearer ` and 20
  characters or more with a digit), and a value of 16 characters or more with letters and digits given to a name that
  ends in key, token, secret or password (`OPENAI_API_KEY=…`, `"apiKey": "…"`, `password: …`, also inside JSON's
  escaped quotes), whose name stays; a UUID given to such a name is an identifier and stays. A key starts where no ASCII
  letter, digit or underscore comes before it, with or without a combining or format character beside its prefix, and
  the expressions read text the same way in Swift and in the page. A tool that cuts a page's text (a snapshot's names and values, `browser_wait_for`,
  `browser_console_messages`, `browser_network_requests`, `browser_evaluate`) takes them out first (`BrowserAgentTools.scrub(_:)`). A picture leaves
  them out too: `browser_screenshot` and the picture of an element the person picks are taken with the keys made
  transparent and the page put back right after (`CredentialText.covering`). In Yardlet's isolated world of each frame
  the tools reach (a frame from another site on its own session), a script given the same expressions
  (`CredentialText.pageShapes`) finds the fields whose value holds one and the innermost elements whose text holds one,
  in the document and its open shadow roots, and sets their `color` and `-webkit-text-fill-color` to transparent, with
  no text shadow or transition, as `!important` inline styles; then it puts back the styles they had, or takes away the
  `style` attribute it added. An element's text goes blank as a whole, so a key split over a highlighted code's elements
  takes that code block with it, and a frame puts itself back after twice the capture's time limit should Yardlet's call
  not come. A secret with none of these around it (a Slack signing secret or an AWS secret access key on its own, a
  password of letters alone) is not found; a key drawn
  where no style reaches (a canvas, an image, a closed shadow root) stays in a picture, and a script that changes a
  value before returning it gets past the shapes: this keeps keys out of a task's history by accident, not from an agent
  set on reading one. "Hide keys and tokens" in Settings → Browser (on by default) turns it off, in a team-signed build
  only and after Touch ID or the login password (`VaultCenter.setHidesCredentials`). `update_setting` takes the same
  call, after the person allows it on the task's approval card ("Settings tools" below), so Touch ID or the password
  still comes; nothing else changes it, and the choice is kept in a keychain item of Yardlet's own (service `‹bundle id›.vault.settings`, there only while keys are shown)
  rather than in Yardlet's preferences, which a task's commands can write. The rules for password fields and the vault's
  values above apply either way.
- **Log and notifications:** Fills and refusals are logged in `~/.yardlet/vault/usage.jsonl` (no values) with the task,
  harness, site, kind and confirmation method. A notification goes out only when the person has something to do (waiting
  for Touch ID, or an item the agent named by its name refused because it is for another site). The panel header shows
  "Vault" for 4 seconds (`Notification.Name.vaultFilled`).
- **Who asks:** The harness's own tool approval (Claude by its permission mode, Codex by its approval policy). Yardlet
  asks for Touch ID (or the login password when there is none) only when the item's step is "Every time", or when it is
  "While unlocked" and the vault is locked.

### Task suggestion tools

These carry over the `ccd_session` server tools of the Claude app with the same names and the same use. Both
tools carry `readOnlyHint: true`, `openWorldHint: false` and the `anthropic/alwaysLoad` and `antigravity/alwaysLoad`
metadata. When Yardlet groups tools in Auto, it lists `spawn_task` directly so the conversation can draw the chip.
An agent can find `dismiss_task` with `search_yardlet_tools` and withdraw the chip through `call_yardlet_tool`.
Claude Code honors its per-tool load hint for listed tools. Antigravity CLI from 1.5.26 loads an ACP client's MCP
servers lazily through its `call_mcp_tool` unless the client asks otherwise, so Yardlet names the task's own server, and
no other, in `_meta.antigravity.eagerMcpServers` (section 3); Antigravity then loads its tools within its shared budget
(docs/CONNECTORS.md, "MCP Code Mode").
They start no model turn and change no files or harness.

| Tool | Arguments | Behavior |
|---|---|---|
| `spawn_task` | `title`, `prompt`, `tldr` (required), `useWorktree`, `cwd`, `parent_task_id` and `chat` (optional; `chat` starts it as a chat with no project, not together with the other location arguments). The schema asks for `title` and `tldr` in the language the person writes in, where the Claude app's asks for English sentences and a title that starts with a verb, since the person reads the chip | An error when the prompt is empty or longer than 32,000 characters. `cwd` is the same argument as in the Claude app (an absolute path to another project root; a relative path, `.`/`..`, a missing folder or something that is not a folder is an error with the Claude app's exact sentence), `parent_task_id` is a task ID from `list_tasks` or `"self"` (a wrong format, a missing task or an archived task is an error), and giving both is an error. The answer includes where it starts ("in /path, nested under this one", "nested under task … (title) in project"). Otherwise it makes an ID of `task_` + 8 hex digits and answers "Noted (task_id: task_…). A chip is showing for the user in Yardlet: one click starts it as a new task nested under this one, or they ask for it here, in this conversation, or dismiss it. …". It saves nothing: the conversation draws the chip from this call and its answer (the title cut at 200 characters and the summary at 2,000) |
| `dismiss_task` | `task_id` (required), `reason` | An error for a wrong format. It records "dismissed" for that task, which removes the chip, and answers "withdrawn". When the task was already started, dismissed or asked to be done here ("asked for … to be done here"), it says so |

- Differences from the Claude app: the app puts suggestions in a queue (at most 20) and adds the waiting list to the
  result. Yardlet has no queue, and also takes `useWorktree` (in the Claude app, `use_worktree` of `start_session` and
  `useWorktree` of a saved suggestion) and `parent_task_id` from Yardlet's child task structure. `cwd` is the same, except that a folder that is not a Git repository starts in that folder without a worktree.
- When the folder it would start in is gone as the person presses Start (the suggesting task's own, one named or one
  chosen in Options), the chip says so and no task is made; Start can be pressed again. Options still open then, and
  a folder chosen there counts instead of the one that is gone.
- The chip is recognized by a sentence only Yardlet's answer has ("…for the user in Yardlet") and by `task_id`. So the
  Claude app's `spawn_task` (`mcp__ccd_session__spawn_task`) in a conversation imported from the Claude app does not
  become a chip. When a connector tool's name clashes with `spawn_task` or `dismiss_task`, it is left out of the list
  and calls go to the Yardlet tool.

### Widget tool

`show_widget` draws an HTML view in the conversation for the person, with the Claude app's name and arguments for its
own tool of that name. Yardlet offers it to every harness but Codex, whose model has the `visualize` skill and its
thread's folder for it (docs/CONVERSATION_MEDIA.md, "Codex visualizations"); only with the app, as the task suggestion
tools. It has `readOnlyHint: true` and `openWorldHint: false`, is not loaded always by Claude Code (it stays behind
its tool search; only `antigravity/alwaysLoad` is set, so Antigravity lists it directly), and goes into Claude Code's
`--allowedTools`.

| Tool | Arguments | Behavior |
|---|---|---|
| `show_widget` | `title`, `widget_code` (both required) | An error when `widget_code` is empty or over 1 MB. Otherwise, on the Mac and on Windows, it draws the view once off screen (within about 3 seconds) and answers with Yardlet's words ("Shown to the person in Yardlet's conversation, drawn from this call's widget_code."), the drawn size and theme, the page's first script errors and a JPEG of the view; where it cannot draw it, or on other platforms, it answers "… They see it and you do not, so say in words what matters." It saves nothing: the conversation draws the view from the call's arguments, which the harness keeps (docs/CONVERSATION_MEDIA.md, "Views from other harnesses") |

- The view is recognized by the words only Yardlet's answer has, so the Claude app's own `show_widget` in a
  conversation imported from it stays a tool line. An Antigravity `call_mcp_tool` call draws the view from its
  `Arguments` only when the activity is that call (kind `call_mcp_tool`, as saved history has it, or kind `other`
  or none with the title `call_mcp_tool`, `Run call_mcp_tool` or `Run <ToolName> from MCP server <ServerName>`) and
  its `ServerName` is Yardlet's (`yardlet`, or `yardlet_` and 8, 16 or 64 hex digits). The row's label follows the
  same rule. A connector tool named `show_widget` is left out of the list.

### Simulator tools

Ten tools, `simulator_list`, `simulator_attach`, `simulator_detach`, `simulator_screenshot`, `simulator_snapshot`,
`simulator_tap`, `simulator_swipe`, `simulator_type`, `simulator_press` and `simulator_handoff`, see and drive the iOS
simulators, Android emulators and Android devices the task attached, each in a Simulator tab of its own, and hand one to
the person as `browser_handoff` hands a tab (`SimulatorToolCatalog`). They are listed while Settings → General → Simulator
was on as the session started or resumed and a platform's devices can be used, and are not in the fallback list built
into the server. A simulator or emulator another task's agent uses is not shared: `simulator_attach` gives the task a
copy of its own, which Yardlet deletes when the task lets go of it, when the switch turns off and when Yardlet quits; a
real Android device stays one task's at a time. Their arguments, the person's approval of each device, the coordinates,
the limits and the copies are in [SIMULATOR](SIMULATOR.md), "Agent tools" and "Copies for another task".

### Session tools

Reading, messaging and waiting on other tasks, child tasks, subagents on other harnesses, archiving tasks, listing,
adding, hiding and showing projects, and listing accounts (`SessionToolCatalog`). The names are one set that puts the
Codex app's `codex_app` tools (`list_threads`, `read_thread`, `wait_threads`, `send_message_to_thread`, `create_thread`
and `set_thread_archived`) into Yardlet's words. All have `openWorldHint: false`, and the eight that read (including
`list_projects`, `list_accounts` and the three personal-agent tools) have `readOnlyHint: true`. There is no `_meta` `anthropic/alwaysLoad` (Claude Code
keeps them behind tool search). The descriptions say only what each tool does, not when to call it. Inputs have
`additionalProperties: false`. A `harness` argument takes a harness's ID (`claude-code`, `antigravity-cli`) or, in
any case, its name, short name or executable (`Antigravity`, `agy`) when only one harness has it
(`HarnessCatalog.harness(named:)`). One Yardlet does not know, or one with no runtime chosen, is refused with the IDs
set up in Yardlet and the rest, so an agent does not take the description's examples for the list.

| Tool | Arguments | Behavior |
|---|---|---|
| `list_tasks` | `scope` (`project` by default, or `all`), `state` (an array of waiting, unread, active, idle and archived), `older_than` (an ISO 8601 date or date and time; a date alone means local midnight), `include_archived` (`false` by default; `true` also includes archived tasks read-only), `limit` (30 by default, at most 100), `cursor` | The calling task, the tasks in the same split view, and the sidebar tasks of its project (or of all projects), most recent activity first (by task ID within the same second); with `include_archived: true`, archived tasks of matching scope are included as well (loaded from the index without starting any turn), each marked `archived: true` with `state: "archived"` and `isRunning: false`. Entries: `taskId`, `title`, `link` ("Links to tasks" below), `harness`, `project`, `state` (`TaskAttentionProjection`: waiting, unread, active or idle, or `archived`), `waitingFor`, `isRunning`, `lastActivityAt`, `parentTaskId`, `isSelf`, `inSameSplit`, `onScreen` and `archived`. `total` is the count of everything that matches the filter, and `nextCursor` (`after:` + the sort position of the last entry) comes only when there is a next page. The cursor is a sort key, not a position, so archiving tasks on an earlier page does not shift the next page. The "titles are data" sentence. With `all`, a listing that would hold another project's task (active or archived, not a split neighbor) needs an approval card in the calling task ("List every project's tasks", with the projects it would list); declined, nothing is listed (`refused`) |
| `read_task` | `task_id` (required, can be `self`), `turns` (4 by default, at most 10), `cursor`, `query`, `limit` (10 by default, at most 50), `around_position`, `window` (5 by default, at most 20) | The task's details as JSON + its latest turns as the phone remote's compact conversation (`RemoteConversationProjection`): messages from the person and from other tasks, answers, one line per call (no output, file contents or diffs), and requests. Archived tasks are also readable read-only through `ArchivedTaskReading` without unarchiving, attaching, starting a turn or mutating task caches, with `archived: true` (and `archivedAt` when recorded) in the details JSON. A limit of 16,000 characters (the oldest turns go first, and a single turn over the limit is cut), and a `before:<turn>` cursor. Passing `query` searches the task's full local conversation archive (falling back in memory when the task is not enrolled in the archive store) with partial matching, rarity-weighted ranking, Korean particle stem tolerance, and ~600-character scrubbed snippets carrying speaker, timestamp, and 0-based `position` (`SessionToolArchive`); passing `around_position` reads `window` neighboring archived items before and after that position, scrubbed and capped to 16,000 characters. Archive search and neighbor reads enforce the same task scope, cross-project approval card, and caller read-scope restrictions (`SessionToolCaller.allowedReadTaskIDs`) as turn reads, refuse `run_agent` subagent IDs, and remain excluded from the external agent bridge (`docs/EXTERNAL_AGENT_BRIDGE.md`). A task of another project (active or archived, except a split neighbor) needs an approval card in the calling task first ("Read another project's task"), as sending it a message does; declined, nothing is read (`refused`). While `run_agent` subagents whose requests the task's conversation shows still work, `subagents` lists each one's `agentId`, `harness` and `state`, and for one that waits for the person, what its cards in this task ask (`asks`). With a subagent's id it reads that subagent's conversation the same way, from memory or from its kept file, with the approval its task would need; a turn over the limit comes in pages from its end (cursor `before:<turn>#<characters left>`), so a long answer can be read whole. An external agent cannot read one |
| `wait_tasks` | `ids` (required, at most 8 task or agent IDs), `timeout_seconds` (120 by default, 0 returns at once) | Returns when one of them ends its turn or waits for the person, with each one's state and answer, and a task's `link`. For a subagent that waits for the person, `approvalIn` is the task whose conversation shows its cards, as a link, and `asks` what each card asks: it goes on once the person answers there. A step its harness goes on with while a card is open leaves it waiting. A foreground `run_agent` that returns while its subagent waits says the same. The answer is every message its latest turn said to the person since the person last wrote into it, in order, a blank line apart, so a report written before a last call is not lost behind the line that closes the turn; none while it still works, and none for a task whose turn the person stopped (state `stopped`); at most 32,000 bytes, the latest kept, then cut to 8,000 characters. For one that waits for room (state `queued`, "Limits" below), it waits until that one starts and then ends or waits for the person. It does not go past the call deadline (below). Tasks of another project among them need one approval card for the call first, a line for each, as for `read_task` |
| `send_message_to_task` | `task_id` (a task ID, or a `run_agent` agent ID), `message` (required, 32,000 characters), `person_quotes`, `quote_latest_person_message`, `notify` (default true for direct child tasks of the calling task, false for other tasks) | The same path as the composer, with the receiving task's model, permissions and account: a new turn for an idle task, and Steer into the turn for a running one (it does not stop the turn). A Claude Code task a usage limit stopped, waiting to continue once it resets, holds the message in its queue and takes it right after that continue ("it continues when the limit resets at …; this message goes right after"), as Claude Code holds what comes during its own wait; a schedule's run and CI auto-fix wait the same way, and only the person's own message goes at once. For a direct child task of the calling task (`parentTaskID`), Yardlet automatically delivers the turn's final reply once to the calling task when the turn finishes under the same completion rules as `create_task` unless `notify: false` is passed; for any other task (parent, ancestor, sibling or peer), `notify` defaults to `false` and automatic turn-end delivery runs only when `notify: true` is passed explicitly. When the receiving task was started from this task (`parentTaskID`), the message reads as a follow-up instruction for the work handed over; otherwise as another task's message ("Shape of a sent message" below). Refuses slash commands and the task itself. Sending to a task of another project (except a split neighbor), or to a task that runs without asking, needs an approval card in the calling task. An agent ID reaches that `run_agent` subagent instead ("Messages to a subagent" below) |
| `create_task` | `prompt` (required), `harness`, `model`, `effort`, `permissionMode` (in the harness's own values as for `create_scheduled_task`; below the table), `account` (an ID or name from `list_accounts`; assigned automatically when omitted), `project` (a name or folder), `chat` (as a chat with no project: a new chat folder, no approval card, not together with `project`), `topLevel` and `parent_task_id` (after the table below), `wait`, `notify` (default true) | Creates a sidebar task nested under the calling task (`parentTaskID`) and sends the first message as the calling task's message ("Shape of a sent message" below). It does not move the window. Another project, or a folder outside the calling task's when neither is a project, needs an approval card. With `wait` it waits until the end of the first turn. Unless `notify: false` is passed, Yardlet automatically delivers the turn's final reply once to the calling task when the turn actually finishes (once blockers such as child tasks, subagents, background commands, approvals and question cards clear), including failure or usage-limit stop reasons with any reply produced up to that point. Delivery is skipped when `wait` or `wait_tasks` already returns the settled answer to the caller, when the child messaged the caller and ended the turn with no further tool calls (a mid-turn message followed by more work or by messaging a different task does not suppress the final reply), when the caller no longer exists or is archived, and for replies to messages sent directly by the person; pending deliveries and delivered turn IDs persist across app restarts so an interrupted or queued turn still delivers once when it completes and never delivers the same turn twice. When there is no room, the task appears in the sidebar at once and waits in the queue with its first message (`Queued task …`, "Limits" below). The answer has the new task's link on a line of its own (`Link: [title](#<task id>)`), or in `link` with `wait` |
| `run_agent` | `harness`, `prompt` (required), `model`, `effort`, `permissionMode` (as for `create_task`), `account` (as for `create_task`), `folder`, `background`, `notify`, `clean` (see below) | Starts one harness session headless, sends the prompt and returns the final answer as the tool result (first line `agent_id: …`). No sidebar row. The calling task's folder, an automatically assigned account and the permission below the table (read-only when the calling task is read-only or `permissionMode` reads only; refused when that is not possible). Yardlet treats the subagent at the level its harness runs at, never freer than its caller: one running in Bypass permissions, Full access or Antigravity's bypass, because its caller does, gets none of Yardlet's cards, and one that would inherit a freer permission than a subagent calling it has drops to its harness's default. What a subagent starts (a task, a subagent, a schedule) inherits the subagent's own options, not its host task's, and may not choose a mode freer than the subagent's (`sessionToolCallerOptions`). With `background` it returns the ID at once, and the answer comes through `wait_tasks` or a message. A subagent that ends after its call returned (one in the background, or a foreground one that outlasted the call) while no `wait_tasks` call waits for it sends the calling task one message, `Ended (<state>). Its id is …` with its answer so far, delivered as any message between tasks is; `notify: false` turns that off, a subagent's own subagents tell no one, and those that stop with the calling task's turn (its stop button, archiving or deleting the task) tell nothing. A subagent that ended, however it ended, waits on no one: its requests leave the calling task's conversation and no longer keep that task waiting. One whose harness ends its events without a last word (its process exited, its connection dropped) ends as failed, after its last Codex state, as a task's turn does. One whose turn a plan limit stopped ends as failed as well, its state naming the limit, its reset and the provider's words (`failed: plan limit reached, resets 2026-11-25T00:05:52Z: "…"`), with what it said before the limit as its answer, and one whose Antigravity turn ended on the CLI's error notice ends as failed with its words (`failed: Agent execution terminated due to error.`); a failed state carries its reason in the result, in `wait_tasks` and in the message. When there is no room it queues with state `queued` (`Queued agent …`, "Limits" below), and a foreground call waits for room and for the end within the call deadline. It leaves no history in the harness itself (Claude `--no-session-persistence`, a Codex ephemeral thread, Pi `--no-session`; a harness with no way to do this keeps it, and Antigravity CLI's conversation is then imported only into the subagent's own folder, docs/NATIVE_SESSION_STORAGE.md, "Antigravity CLI conversations"), so it cannot continue after Yardlet quits: the quit ends it, or one waiting for room, with state `interrupted when Yardlet quit; it cannot continue`, keeps its conversation with what it said last as its answer and any request it still waited on as expired, and the next launch holds it again under the same ID (written down in `Yardlet.sessionTools.interrupted`, read once; one still running is in `Yardlet.sessionTools.running`, so a crash or power cut ends it the same way) for `wait_tasks` and tells its calling task in that message, under the restart setting and within a day. After it completes, its session stays open for a follow-up for a while ("Messages to a subagent" below). While it works, its task counts as running even after its own turn ended: its row shows that something runs, a request of the subagent shows on the row, the home page, the badge, a notification and a paired phone as a request of the task itself (`TaskAttentionDetail.idleRequest`), without giving the task a turn or a new result, the quit confirmation lists the task and Restart When Tasks Finish waits. The description says what it suits: another harness or account, a chosen model or effort, or work that goes on past the calling turn. On the calling task's own harness, that harness's own subagent tool keeps the subagent in the task's history (Claude Code's `Agent`, under `<session>/subagents/`; Codex's `spawn_agent`, a thread whose source names the parent thread); only the model calls those, inside its turn, and neither Claude Code 2.1.309's control requests nor Codex App Server 0.165's methods start one from outside |
| `archive_task` | `task_ids` (required, at most 30 task IDs; `self` and its own ID are allowed, and a duplicate counts once) | Archives with the sidebar's archive (`AppModel.archive(_:)`): archives the provider session, attached or not (Codex `thread/archive`), archives the index entry, and cleans up a Yardlet worktree that no task uses. When the calling task runs at a level that asks, one approval card ("Archive task"/"Archive %d tasks", or "Archive this task" when it is the task alone; per task "• title · project", itself "(this task)", child tasks that go with it "(started by this task)", and when itself is included, at the end "This task's turn stops after this call, and its conversation ends."); no card when the task runs with bypass permissions or full access (`sessionToolAsksPerson`). When another task is running (a turn, a shell command, a subagent, a provider background task its conversation shows running (Claude Code's background shells and agents) or a Codex background terminal), has messages waiting in its queue ("messages wait in its queue."), waits for approval or an answer, is switching accounts or being edited, or has an unsent draft, it refuses before the card, and it also refuses when the task starts running while the card waits. For itself, see "Self-archive" below. Result JSON `{archived, notArchived, tasks:[{taskId, title, archived, reason, worktree, retry}], alsoArchived, keptChildTasks, note}` (the last two only for a self-archive), with `isError` when nothing was archived. `retry` is there for each task left as it was: `later` while it works, waits or changes, and `no` for the person's unsent draft, a declined card or a task already archived. Argument errors are `Not archived: …` |
| `list_projects` | none | The projects in sidebar order, then the hidden projects. JSON `{projects:[{projectId, name, folder, otherFolders, tasks, pinned, hidden, containsThisTask}], note}` (flags only when true). With no projects, "No projects in Yardlet; every task is a chat." |
| `create_project` | `folder` (required: an absolute or `~` path) | `ProjectStore.ensureProject(forRoot:)`, the same as the sidebar's "Add project": a new project named after the folder. A folder that is already a project's gives that project back and adds none ("already holds this folder"), and a hidden one shows again ("in the sidebar again"), as Add project does. It does not touch the selection or the new task screen, and makes no folder: a path with no folder, or one that is neither absolute nor from `~`, is refused (`Nothing was added: …`), and the agent makes the folder with its own tools, under its own permissions. In a task that asks (section 6, "Approvals"), Yardlet's card asks first each time ("Add a project to the sidebar?", or "Show a hidden project in the sidebar again?" for a hidden one, with the project and the folder); a folder already in a shown project changes nothing and asks nothing. `create_task` in the new project still asks as for any other project. The result names the project and its `projectId` |
| `hide_project` | `project` (required: a name, folder path or `projectId`) | `ProjectStore.hide`, the same as the sidebar's "Remove project". The folder, tasks and schedules stay, and its tasks leave the sidebar with it. It does not touch the selection or the new task screen. In a task that asks, Yardlet's card asks first each time ("Hide a project from the sidebar?", with the project's name and folder); declined, nothing changes. For a shared name the visible project comes first, and if several still match, an error asks for `projectId`. When it is already hidden, "already hidden", not an error. Argument errors are `Nothing was hidden: …` |
| `show_project` | `project` (required: a name, folder path or `projectId`) | `ProjectStore.reveal`. For a shared name the hidden project comes first. In a task that asks, Yardlet's card asks first each time ("Show a hidden project in the sidebar again?"). When it is already visible, "already in the sidebar", with no card. Argument errors are `Nothing was shown: …` |
| `list_accounts` | `harness` (the calling task's by default), `model` (for the limits of one model or its group; the calling task's by default) | That harness's accounts (the same as the account list of the new task screen), after the account list's check (`.ifStale`, at most 8 seconds), as JSON `{harness, model, models, accounts:[{account, name, signedIn, automaticAssignment, newTaskAccount, offersModel, runningTasks, checkedAt, limits:[{name, usedPercent, resetsAt, model}]}], automaticChoice, automaticReason, roomElsewhere, harnesses:[{harness, name}]}`, `models` being the model ids the harness last offered Yardlet on any of its accounts (their model menus' lists, kept across launches; left out before it has offered any), `offersModel` whether the account offers `model` by its own list (left out when Yardlet cannot tell; below the table), `automaticChoice` and `automaticReason` the account `create_task` and `run_agent` take without one and why (the pick, else the account new tasks start on), `roomElsewhere` the note below the table, and `harnesses` every harness set up in Yardlet. Times are ISO 8601 in this Mac's time zone. No model turn |
| `list_personal_agents`, `read_personal_agent`, `read_personal_agent_thread` | none; `agent` (a reference or name) and `cursor`; `agent`, `thread_id` and `cursor` | Read the person's ChatGPT dots, not Yardlet tasks, through the app's watch of the account Personal agents follows (docs/PERSONAL_AGENTS.md, "Agents reading the dots"): the dots with their Activity and bound threads as JSON, a conversation page as text, a thread's turns as `read_task`'s compact text. Read-only; a thread the transport did not list for that dot is refused. In a task that asks, the task's first read of the three asks once on Yardlet's card ("Allow this task to read your personal agents?"), and its later reads, direct or inside a wrapper, go without one; calls made while the card waits wait on it. No model turn |

**Messages to a subagent.** `send_message_to_task` with a `run_agent` agent ID as `task_id` sends the message to that
subagent's own harness session, with the same refusals as for a task (empty, slash command, over 32,000 characters),
and refuses the subagent itself, an external agent and a routing evaluation judge. The calling task's own subagents
and those of the task it runs in take it without a card; one hosted by a task of another project (except a split
neighbor), or one that runs without asking when the sender does not, needs the same approval card as a task would.
From the subagent's own caller the message goes as it was written, as its prompt did; from anyone else, or with
`person_quotes`, it goes in the envelope of a message between tasks. What happens depends on the subagent's state:

- Queued, starting, or sending the message that starts a turn (until Codex answers `turn/start`): the message waits
  and follows that message once the turn has started.
- Running or waiting for the person: Steer into its turn, as for a running task (Codex `turn/steer` into the active
  turn; Claude Code, and Antigravity CLI with live steering, a follow-up read at the next step). The conversation
  shows the message where it was sent. A message its turn cannot take is held, and the held messages, joined, start
  the next turn in the same session as soon as the current turn ends: on a harness that takes no message during a
  turn (ACP and Pi RPC otherwise), when Codex has no active turn to steer, when a message held at the start fails to
  steer, and when the harness hands a follow-up back unread (`returned`). Going on to that turn, the subagent does not
  end in between: it keeps its place, closes no other waiting subagent, and `wait_tasks` and the `Ended (…)` message
  wait for the last turn. When that turn cannot start, the subagent ends as failed with "the messages sent while it
  worked were not delivered: …" and the reason, after the checks below: its session closes, or stays open when only a
  plan limit stops it.
- A follow-up Claude Code has not read when the turn ends, or reads at the turn's end without joining it, starts a turn
  of its own in the CLI, so the subagent stays running into that turn. It ends instead when the follow-up is dropped (cancelled, discarded or refused), or when
  no turn has started 30 seconds later (`SessionToolPolicy.steeredTurnWait`).
- Completed with its session still open: a new turn in the same session (no new `createSession`), under the same
  room rules as a new subagent (it queues when there is none). Before the turn starts, as before a new subagent's,
  the harness must still be set up and the account valid, or the session closes and the message is refused; an
  account at its plan limit refuses the message and keeps the session for after the reset. The same checks run again
  when a queued turn gets room: it then ends as failed with the reason, its session closed, or kept open for a plan
  limit. `wait_tasks`, the `Ended (…)` message and the kept conversation then carry that turn's answer, and the Agents
  pane shows every turn. Until the new turn's message is in its conversation (for Codex, the new turn in its thread),
  it has no answer, so a turn that fails to start never reports the earlier turn's answer as its own.
- Failed with its session still open (a plan limit stopped its next turn): as completed with its session open.
- Failed, stopped, interrupted, or completed with its session closed: refused with "ended (…) and its session is
  closed, so it cannot continue", naming a new `run_agent` or `create_task` instead. An ID whose subagent this launch
  no longer holds but whose kept conversation the calling task has gets the same answer.

A completed subagent keeps its harness session, its event stream and its agent tool server open, still without a
history in the harness and without a sidebar row, and it does not come back after Yardlet quits. While it only waits
it is not running: it does not keep its task running, hold the quit confirmation or Restart When Tasks Finish, refuse
`archive_task`, count against an account's running tasks or hold an account switch. Its session closes (`close`,
its events and its agent tools released) 15 minutes after its last turn ended (`SessionToolPolicy.idleAgentRunLife`); when more than four wait at once (`idleAgentRunLimit`), the one
that has waited longest closes first. It also closes at once when its task is archived or deleted, when its account is
removed, when it is stopped, when Yardlet quits, when the harness memory saver sweeps under memory pressure, when its harness runtime changes, and
when its harness ends its events. The task's resource attribution counts its process while it waits.

**Clean subagents.** Set `clean: true` on `run_agent` to exclude personal instructions, memory and skills from the
new session. Omitting it or passing `false` uses the normal launch. The caller still chooses a folder and prompt,
and the usual account assignment, permission ceiling and approval handling apply. This controls what the harness
loads automatically. The agent can still read files its permission mode allows.

| Harness | Clean launch |
|---|---|
| Claude Code | Runs the selected account's CLI with `--safe-mode --disable-slash-commands --strict-mcp-config` and `CLAUDE_CODE_DISABLE_AUTO_MEMORY=1`. The same `CLAUDE_CONFIG_DIR` and native sign-in are used. Safe mode also skips workspace customizations, installed plugins, hooks and MCP servers. Yardlet omits its own instructions and MCP server for this run. Built-in tools and administrator-managed policy still apply. A CLI that rejects the flags fails at startup. |
| Codex | Refused. With memories and skill instructions off and `project_doc_max_bytes=0`, App Server 0.174.0 still sent the marker from `$CODEX_HOME/AGENTS.md` in the first model request. |
| Antigravity CLI | Refused. With `agy acp --include-default-customizations=false`, version 1.5.25 still advertised personal skills on a signed-in session. The print-mode slash-command switch does not apply to Yardlet's ACP sessions. |
| Grok Build | Refused. With `--no-memory`, the CLI still discovers instructions and skills. |
| Kimi Code | Refused. `--skills-dir` controls skill discovery. Complete instruction and memory isolation on ACP is unverified. |
| Muse Code | Refused. The MSP host's workspace trust setting controls workspace skills and rules. Personal context isolation is unverified. |
| Kiro CLI | Refused. The v3 ACP engine can use the CLI login. Isolation of personal instructions, memory and skills on that engine is unverified. |
| Cursor Agent | Refused. Its print CLI exposes mode and sandbox options. Isolation of rules, memory and skills with the signed-in account is unverified. |
| OpenCode | Refused. Version 2.4.5 discovers the user's configuration. Its ACP command has no verified switch to exclude all personal context. |
| Hermes Agent | Refused. Version 0.21.2's chat path honors `--ignore-rules`. Its ACP session constructs the agent without the corresponding context-file and memory exclusions. |
| Pi | Refused. `PI_CODING_AGENT_DIR` also selects the credential store. Yardlet has no verified clean RPC launch using the selected account. |

Yardlet rejects an unsupported harness before queuing or sending the prompt. It never substitutes another account,
creates a temporary account home or copies credentials for a clean run.

Room on other harnesses: when no account of the harness in question has room for the task's model (`AccountRouting.pick`
falls to `nearlySpent`, the case its reason words as "every account is nearly out"), `list_accounts` adds `roomElsewhere`, and
`create_task` and `run_agent` add the same line after their `Account:` line, for example "Every Claude Code account is
nearly out. Room elsewhere: Codex (7 day limit 28% used), Antigravity CLI (Claude and GPT · 7 day limit 0% used)." It
names each other harness set up in Yardlet that has an account in automatic assignment (for Antigravity CLI, which
automatic assignment never uses, the account its new tasks start on), signed in, with room, and the window that decides
for the model with the most left (`AccountRouting.mostRoom`), under the same 10% line. A limit of
one model or of a group of models (`AccountUsageMetric.model` and `modelGroup`) stops only those, so a harness with one
group spent still has room in another. It reads the limits Yardlet already holds: the other harnesses are not checked
again, and one with no reading is not named. Otherwise the line and the field are left out, so an answer with room at
home is unchanged. It is advice for the calling agent only: nothing moves to another harness, the account still goes as
above, and the agent passes `harness` itself. `read_task` does not repeat it, because it goes stale.

Links to tasks: a reply opens another task when it links to it, as the Claude app and the Codex app open
theirs (`TaskLink`): `[title](#<task id>)` with the task ID in either case, or a harness session ID that is a UUID; the
Claude app's `#local_<id>`; the Codex app's `codex://threads/<id>`; and `conversation://<UUID>`, as Antigravity links its
subagents and other conversations, which opens the task's own subagent with that ID beside it, or a task as above, and
never goes to another app. A click opens the task in the window, ⌘-click in a
new tab; the link's menu also opens it in a new tab, a split view or the side panel, as the task's sidebar row's menu
does, and copies it as the Markdown it was written in. Yardlet has no URL scheme of its own. Every
session tool result that names an open task carries that link ready to write, so an agent copies a value rather than
recalling a format: `link` in `list_tasks`, `read_task`, `wait_tasks` and `create_task` with `wait`, a `Link:` line in
`create_task` without it, and `taskLink` in `list_task_runs` (`SessionToolText.link`). The title is the link's text on one
line, with the characters that would end the link, format its text or split a table cell (``\ [ ] ` * _ ~ < |``)
backslash-escaped as CommonMark escapes them. Only the `list_tasks` description says what a link does. A short task ID
(its first eight digits) is not a link: an anchor of eight hex digits is also a `#RRGGBBAA` color, and agents link a
task by its whole ID.

Task references: `task_id`, `task_ids`, `ids`, `parent_task_id` and `continueTaskId` are read the same way (`sessionToolTask`), as a whole
task ID in either case or `"self"`. `read_task` also resolves archived tasks read-only without starting a turn; every
other tool refuses an archived task (`archived`, read from the index without starting a turn; the person can unarchive
it). What names no matching task is answered for what it is: a subagent's ID, a task suggestion's `task_…`
ID (with the task the person started from it, if they did), or an ID Yardlet has no task for (`not_found`). Yardlet does
not take a task ID cut short, as agents write one in prose; one that begins exactly one task's ID is answered with that
whole ID. A `read_task` cursor that names no turn of the task says whether it is `list_tasks`' cursor or another
task's.

Results a parent read: a child task's finished result its parent task already has leaves the person's attention
(`SessionRecord.isParentRead`, the index's `parent_read` column): the Dock badge, Next Task Needing Attention (⌥⌘A),
the activity view, the menu bar, the home and the phone's `attention` no longer count it, a sidebar grouped by state
places it as idle, and `list_tasks`, `read_task` and `wait_tasks` call it `idle`. The sidebar's blue dot stays until
the person opens the task. The parent is the task the sidebar nests the child under, not a subagent it runs or a task
further up, and it has the result when the child's turn ended without failing, a plan limit or anything waiting on the
person, and then either the parent read the latest page with `read_task` (no `cursor`) or got the answer from
`wait_tasks`, or the turn's last call was a `send_message_to_task` to the parent that the parent took at once (an idle
parent started a turn on it, a running one got it in its turn). A report left waiting (behind a turn that takes
nothing while it runs, for the parent to start, for a usage limit to reset or for an account move) is not one the
parent has, nor is a turn that made another call after it. Automatic turn-end delivery received at once by the parent marks the finished result as parent-read in the same way. That a turn reported is kept in memory only, so a turn that
ended on one before a relaunch is unread as before. The person's read clears the mark with the unread mark, and the
next result no parent read clears it.

Where `create_task` puts the task: left empty, the task is nested under the calling task. `topLevel: true`
makes a top-level task with no parent, as if it were created in the new task window, and `parent_task_id` makes it under
that open task (a child task that gives its own parent makes it beside itself). Giving both, or a missing or archived
task, is refused. The approval card for another project and the envelope of the first message stay the same, and the
new task's depth is where it is placed (**Limits** below). The parent sentence of later messages follows the lineage
(`startedFromTaskID`), so a top-level task, or one the person moved in the sidebar, gets them as another task's messages. The name is the same as `topLevel` of the scheduled-task tools and as
`parent_task_id` of `spawn_task`. It matches the Codex app's `create_thread`, which adds a thread to a flat list.

The permission a child or subagent starts with: left empty, on the calling task's harness its own, and on
another harness the same level in that harness's terms (`AppModel.permissionOptions`): Claude Code's
`bypassPermissions` and Codex's Full access (`dangerFullAccess`) run without asking, `plan` and Codex's Read-only read
only, anything else is the harness's default (Codex's Ask for approval). Running without asking comes from the
four-stage table that moving a task to another harness also uses (`PermissionStage`: asks, edits allowed, asks when
risky, never asks), where a stage a harness lacks becomes the next narrower one: Claude Code `manual`, `acceptEdits`,
`auto`, `bypassPermissions`; Codex `askForApproval`, then Ask for approval again, `approveForMe`, `dangerFullAccess`;
Antigravity `default`, `accept-edits`, `auto`, `bypass`; Muse Code `onRequest` throughout, since `muse serve` takes no
approval flag and refuses an approval mode above the one it started with. Cursor Agent and Pi ask for nothing and
read as never asks. `permissionMode` names it in the harness's own
values, one property whose values are each harness's: Claude Code's `default` (Manual), `plan`, `acceptEdits`, `auto`,
`dontAsk` and `bypassPermissions`; Codex's `askForApproval`, `approveForMe`, `dangerFullAccess`, `custom` and
`readOnly`, the choices of a Codex task's permission control, which are the Codex app's ("Codex permissions" below).
Codex also takes `default` and `workspaceWrite` as Ask for approval. A value of another harness, or a harness Yardlet
chooses none for, is refused, and so is one that does more without asking than the caller may, with "the person can
choose it in New Task" (`sessionToolPermission`). Both harnesses are measured on Claude Code's scale
(`scheduleModeCeiling`): plan and Read-only, then the default and dontAsk and Ask for approval, acceptEdits, auto and
Approve for me (a classifier or Codex's reviewer answers in place of the person), then bypassPermissions, Full access and
Custom (whatever `config.toml` says). A caller on another harness counts as acceptEdits, or plan when it reads only, and
a Codex task as the freer of that and its own permission, Custom counting as acceptEdits. A Codex task keeps it as
`codex.runLocation`, which its thread starts with. What a caller that reads only starts reads only as well, also when
that caller is a read-only subagent of a task that may do more, and `create_task` on a harness Yardlet cannot start read
only is refused for it, as `run_agent` is ("this task is read only, and Yardlet cannot run … read only").

The model a child or subagent starts with is one its harness offers; `list_accounts` names those it last offered
(`models`). One the session does not take starts nothing on the harness's default model: `run_agent` answers
`Not started:` with the harness's refusal and the models the session offers (`AppModel.modelRefusal`, for example
"Antigravity CLI does not offer claude-opus-5-5-high to Yardlet (it offers gemini-4-argon, gemini-3.8-flash)"), and
`create_task` makes the task but answers that its first message failed, with the same words. Any task whose saved model
its runtime does not take starts no turn, each message failing with those words, until the person chooses another model
in its model menu, as a Codex task's model selection does. An option with no counterpart in the harness, such as the
agent, sandbox and review choices an Antigravity CLI task kept from print mode, is passed over.

`list_accounts` reads stale catalogs concurrently for accounts reported as signed in and accounts with no sign-in
reading yet. The account check and catalog reads share an eight-second wait, shortened by the caller's deadline.
The tool answers with the latest available lists. Reads still in progress update the cache when they finish.

Models one plan offers: Claude Code and Codex list to each account the models its plan offers (Claude
Code lists Mythos only to the plans that have it), and Yardlet keeps each account's list
(`HarnessModelCatalogStore.offers`). An account whose own list leaves out a model another account's list names does
not offer it (`offersModel: false`); one that has not reported a list yet, or a model no list names (an alias or an ID
the CLI resolves itself), is not judged. Automatic assignment never picks an account that does not offer the task's
model (`AccountRouting`, rule 0). When none of the accounts that offer it is in automatic assignment and signed in,
and the account new tasks start on does not offer it either, `create_task` and `run_agent` start nothing and say so,
rather than leave a task the CLI refuses. An account the agent names is taken as asked.

Codex permissions: a Codex task's permission control, the new-task screen's and a schedule's offer the
Codex app's own menu, in its order and words, each choice with the app's line under it, and send
what the app sends on `thread/start`, `thread/resume` and every `turn/start`:

| Choice | `permissions` | `approvalPolicy` | `approvalsReviewer` |
|---|---|---|---|
| Ask for approval (the default) | `:workspace` | `on-request` | `user` |
| Approve for me | `:workspace` | `on-request` | `guardian_subagent` (the App Server's older name for `auto_review`, which the app still sends) |
| Full access, asked about first in the app's words | `:danger-full-access` | `never` | `user` |
| Custom (config.toml), asked about first and highlighted as elevated | none | none | none: the App Server takes them from `config.toml` |
| Read-only | `:read-only` | `on-request` | `user` |

Approve for me is offered unless the account's `config.toml` sets `features.guardian_approval = false`, and Custom only
where the file sets `approval_policy`, `sandbox_mode` or `approvals_reviewer` (the selected profile's over the top level)
to permissions none of the first three is, as the app reads the file. The app offers Read-only only where policy allows
nothing more; Yardlet lists it only for a task already on it, first, since the session tools keep a task that must read
only on it. Named permission profiles, which the app lists in Custom's place, are not offered. What earlier versions
kept reads as the nearest choice: no value (their Default) and `workspaceWrite` as Ask for approval, which started their
threads the same way, in the workspace sandbox asking on request; `readOnly` and `dangerFullAccess` as themselves.

- **Self-archive (`archive_task` `self`):** The same as the Claude app's `archive_session` with `session_id: "self"`
  ("the conversation ends after this tool result"). It returns the result first (its own entry `archived: true`, note
  "its turn stops here and the conversation ends"), and then `archiveSelfAfterResult` (1) waits for the calling task's
  harness to record this call's result (`sessionToolCallRecords`: the `tool_result` of Claude Code's
  `mcp__yardlet__archive_task`, the `item/completed` of an `mcpToolCall` item of the Codex `yardlet` server; at most 10
  seconds, 3 seconds for a call whose start it did not see). (2) It stops the turn as Stop does (`interrupt(_:)`: the
  Claude control request `interrupt`, Codex `turn/interrupt`). (3) It waits for the stopped turn to end (at most 15
  seconds; past that it archives anyway). (4) It archives itself and the child tasks that go with it in one
  `archive(_:)`. Its own turn is not a reason to refuse. Refusals: called by a subagent ("a subagent cannot archive the
  task it runs in."), already archiving, waiting for the person's approval or answer, a running `run_agent`, a Yardlet
  bash mode command, a provider background task the conversation shows as running (Claude Code's background shells and
  agents), a Codex background terminal, a queued message after the turn, switching accounts, editing or unarchiving, and
  an unsent draft. Child tasks (made with `create_task`, and not since moved by the person in the sidebar, as a session
  the person detached in the Claude app does not go with its parent) follow the Claude app's
  side session rule: those in the same folder or the same Yardlet worktree, or those that have ended (none of the
  reasons that refuse archiving another task, background work included, not pinned, and the child tasks under them in
  the same place have ended too), are archived with it (`alsoArchived`, "(started by this task)" on the card). When one
  that would go with it is still working or pinned, the self-archive is refused ("its child task … works in its folder
  and would be archived with it, but …"). The others stay (`keptChildTasks`; once their parent is archived they are at the top level of the
  sidebar). Until the archive finishes, a `send_message_to_task` to that task and that task's `create_task` and
  `run_agent` are refused with "archiving itself". When a draft, a queued message or a new turn appears during the wait,
  it does not archive, and it leaves the error line "This task was not archived: something in it changed while it
  stopped." in that task's conversation.
- **Shape of a sent message (`TaskMessage`):** Whatever the receiving harness, `<yardlet-task-message from=… name=…>…</yardlet-task-message>` is followed by a blank line and one
  sentence. A closing tag inside the body is defused as `<\/…`. The conversation draws the envelope as a bubble of the
  body alone and puts "Sent from ○○" (a link to the sending task) above it. When delivered into a running turn, it stays
  in view and parts the fold when the surrounding work folds, while background command notices and scheduled prompts
  fold after an answer. The first message of `create_task` is
  Yardlet's envelope and the parent sentence, whatever the receiving harness (`initialPromptSender` of `createSession`).
  For Claude tasks at a level that asks, the first message is not the CLI envelope either: the CLI peer frame tells the
  model to answer with a host tool, and the auto mode classifier does not treat the work inside it as the user's intent
  (in the Claude app, the first message of a side session is also a user message that names its source). The title (the
  fallback title from `firstUserMessage`, `CodexThreadTitle.request`), message editing, editing a failed request and the
  file restore list read the body, not the envelope.
  - **The sentence states facts only, and only its start differs by who the sending task is
    (`TaskMessage.notice(_:senderID:)`):** When the task the receiving task was started from (`startedFromTaskID`, its
    parent unless the person moved it in the sidebar; the lineage at the moment of delivery, `Relation.parent`) is the
    sending task: "Sent by the Yardlet task that started this one (task id …); the person
    did not type it." Otherwise (a sibling, a child task reporting to the task that started it, a task with no lineage):
    "Sent by another Yardlet task (task id …); the person did not type it." Nothing about what to do, and nothing about
    approval. Reading accepts the current sentence and the ones earlier versions wrote (`earlierNotices`). A message
    that a `run_agent` subagent sends goes in the name of the task that started that subagent.
  - **The person's own messages and answers (`person_quotes` and `quote_latest_person_message`):**
    After the sentence comes a blank line, then for each quote "Yardlet found these words in the person's own message in
    task <id>, sent <ISO 8601>:" and `> ` lines (for a conversation without times, ", sent …" is left out). The sources
    are the `.userMessage`s of the sending task's `sessionToolPresentation` (newest first), not counting other tasks'
    messages and background notices, and the question cards the person answered there (`AppModel.personMessages(in:)`).
  - **An answered question card is the person's when the provider's record holds its answers:** Claude Code's
    `AskUserQuestion` result, a Codex `item/tool/requestUserInput` response, and a Codex reply to
    `request_user_input_async` questions that is the person's message (not another task's), whether the Mac, a phone or
    the provider's own app answered. An approval, which an automatic reviewer may give, and a question the person's
    message declined are not answers. An answer goes whole under "Yardlet found the person's answer to a question the
    agent asked them in task <id>, sent <ISO 8601>:", each question answered as "Question: …" over "Answer: …" (the
    options picked, then the person's own words, as the answered card reads them); a question that hides its answer is
    left out. Its time is when the provider recorded the answers (Claude Code) or when the reply's turn started (a Codex
    reply); a Codex `requestUserInput` response has none.
  - **`quote_latest_person_message: true`** quotes whole the message that started the turn the call answers, or the
    newest message before that turn when another task's message, a schedule or a notice started it, then the answers the
    person gave in that turn before the call began, and is refused when there is none of these. The turn is the sending
    task's latest, where a message the provider read into the running turn stays (a Claude follow-up read mid-turn, a
    Codex steer); for a `run_agent` subagent it is the host task's turn that was running when the subagent started, by
    the turns' start times, or the latest when they cannot place it, and only the answers given before the subagent
    started count. What the person sent after that turn began is not passed on: the result says "Not quoted: the person
    sent … after this turn began. To pass one on, give words from it in person_quotes." with each message's time and
    first 80 characters, unless a `person_quotes` phrase in the same call quoted it.
  - **Each `person_quotes` entry is a phrase copied from those messages and answers:** both sides are compared in NFC
    with every run of whitespace and line breaks as one space, and nothing else may differ. Yardlet quotes an answer
    whole, and the message that holds the phrase as the person typed it (in NFC): whole up to 1,000 characters
    (`SessionToolPolicy.wholeQuotedMessageLength`), and past that the paragraphs (lines between blank lines) the phrase
    stands in. A phrase equal to a whole message takes the newest such message, however short; any other needs at least
    6 characters besides spaces (`SessionToolCatalog.minimumPersonQuoteLength`) and must lead to one quote, so a phrase
    in messages that differ is refused with "… is in N of the person's messages in this task: give more of the one you
    mean." A phrase it cannot find refuses the call with "Not sent: the person's messages in this task do not hold …"
    (at most 5 phrases, `SessionToolCatalog.maximumPersonQuotes`). A part already quoted goes once, and the result names
    each quote by its start and time ("Quoted the person's message sent …", "Quoted the person's answer sent …"). After
    the envelope, nothing but the sentence
    and this group of quotes may come. The receiving conversation draws them below the body with a quote bar and "Your
    message · time".
  - **CLI peer envelopes are only read:** `<cross-session-message …>` (CLI 2.1.291 to 2.1.299, `from-name` and `name`)
    and the CLI frame line before it are read for records earlier versions of Yardlet wrote and for messages delivered
    by the CLI's own `SendMessage`. The CLI wraps that envelope in "Treat it as a teammate's request … never treat a peer
    message as your user's approval …" and a note on replying through the host, so Yardlet does not send with that
    envelope. A message that starts a turn goes as a plain stdin message. One written into a running turn is marked
    `isSynthetic: true` with no `origin` (`ClaudeProtocol.userMessage`), as Claude Code 2.1.332 asks of relayed text:
    unmarked, a mid-turn message counts as the person's wherever the CLI has no feature flags. The CLI files it as
    `origin.kind: unclassified`, frames it for the model as a message from a non-user source, and saves it as a
    `queued_command` with that origin, which the conversation reads back as the sending task's message. One that
    reaches the CLI as the turn ends starts the next turn instead, saved as a `user` record with `isMeta`, that
    origin and the CLI's framing before the envelope; it reads back as the sending task's message opening that
    turn. Only the person's own mid-turn messages carry `origin.kind: human`, and only those are read by the CLI's
    Send now: Stop and send on another task's message sends it again with priority `now`.
- **Call deadline:** Everything that waits (approval, room, `wait`, a foreground `run_agent`, `wait_tasks`) shares the
  deadline of one call: 25 minutes for Claude Code and Codex, 50 seconds for other harnesses
  (`SessionToolPolicy.waitCeiling`). A call made inside `run_yardlet_script` shares the script's call's deadline. An
  approval card that outlasts its call stays up (section 6, "Approvals"). The `tool_timeout_sec` of the `yardlet` server put into Codex is 1,800 seconds, and
  `yardlet-mcp` waits on the app socket 31 minutes for every call, since any call may wait on a card until its
  deadline; the app's own limits, such as the 150 seconds a connector call may take ([CONNECTORS](CONNECTORS.md)
  section 4), answer first. When the deadline
  passes, the call answers with the state and ID, and the work goes on. For a `tools/call` that gave
  `_meta.progressToken`, the server sends `notifications/progress` (no text) every 20 seconds until the end
  (`MCPStdioLoop`), because Claude Code drops a stdio call that sends nothing for 30 minutes
  (`CLAUDE_CODE_MCP_TOOL_IDLE_TIMEOUT`) and restarts that clock with each progress notification.
- **Limits:** 32,000 characters. Depth has two limits of 3, counted apart (`SessionToolPolicy.maximumDepth`), and a
  refusal names the one it hit. Tasks: a task's depth is where it sits in the sidebar, how many tasks are above it
  along its parents (0 at the top level), not who started it, so a move in the sidebar, `topLevel`, `parent_task_id`
  and a schedule's placement each set it. As the sidebar nests a task, an archived task above it is passed over and a
  parent that is gone leaves it at the top level; a parent the sidebar lists apart (pinned, in a split view, in another
  project) still counts, and so do levels past the two the sidebar draws. No task is placed below level 3: a task there
  gets no child task and no schedule whose new tasks go under it, whoever asks. Subagents: a task at any level may run
  them. Subagents started by subagents stop 3 below their task (task → subagent 1 → 2 → 3), so a loop cannot fork
  without end, as Claude Code stops its own Agent tool at depth 3. A subagent's `create_task` nests under its task, so
  the task limit applies at that task's level.
  This Mac decides how many child tasks and subagents run at once (`SessionToolPolicy.admitted`). It counts
  per calling task.
  - Under 6, they start at once while the Mac is not strained (`concurrentChildrenFloor`, the number of Claude Code processes the
    Claude app starts on any Mac).
  - Above that, up to one per 3 GiB of memory (`concurrentChildrenCeiling`, 6 when that is under 6; the Claude app's
    `Math.max(6, totalmem / 3 GiB)`) only when the Mac has headroom, one at a time, 10 seconds apart. Headroom means a
    thermal state below serious, memory pressure normal and a 1-minute load average < the number of cores
    (`MacConditionReader.load()`, read once per decision; tests use `MacLoadReading`).
  - Under strain the callers share one floor of 6 instead of each having its own (`strainedTotal`). Strain means memory
    pressure, a critical thermal state, or a 1-minute load average of at least twice the cores; with critical memory
    pressure or a critical thermal state the shared floor is 0. A calling task with nothing running still starts one
    (`strainedCallerFloor`), so a task that waits on its own child never waits for good.
  - `create_task` and `run_agent` calls beyond that are not refused: they queue in request order (each calling task has
    its own order, checked again every 2 seconds) and start on their own when there is room. The results are facts only:
    "Queued task <id> (<task title>), nested under this task; it starts when there is room. wait_tasks with this id
    waits for it." / "Queued agent <id> on <harness>; it starts when there is room. wait_tasks with this id waits for
    it." No numbers are included. The state word is `queued`. When a foreground call gets no room by the deadline, state
    `queued` and "It is queued and starts when there is room; wait_tasks with this id waits for it."
  - A queued child task: it appears in the sidebar as a task under its parent, with no runtime attached
    (`createSession(holdsInitialPrompt:)`, started by `startHeldTask`). "Pending" on the agent card. A
    `send_message_to_task` sent meanwhile goes after the first message ("that task is queued, and this follows its first
    message when it starts."). `archive_task` refuses with "it is queued and has not started.". The held messages stay
    in `Yardlet.sessionTools.queued` and queue again after a restart. When the person sends in that task first, the
    first message goes into that turn.
  - A queued subagent: `AgentRun.State.queued`, "Pending" on the agent card and the conversation card; stopping it takes
    it out of the queue. A quit ends it as `interrupted`, as one at work (`run_agent` above); it is not queued again.
  - A child's last reply (a task's or a subagent's) that its calling task cannot take yet, because that task changes its
    account, is being edited or has used up its plan limit, waits in `Yardlet.sessionTools.heldReplies` and goes once
    when it can. One that could not be delivered (its folder is gone, the harness is signed out) stays there too and is
    tried again when something changed: a turn of the calling task starts or ends, its folder or its account is back,
    another reply arrives, or Yardlet starts. It is dropped when the calling task is archived or deleted.
  - Stop: when the person stops, archives or deletes a task, its queued child tasks leave the queue, those of its subagents too, and so does the task itself when it is queued; a child already at work goes on. A reply
    from a child that ends later waits in `heldReplies` (`waitsForPerson`) until the stopped task's next turn, so it
    does not start the task again. "Stop agent" on a pending child task takes only that one out, and the calling task
    gets "Ended (stopped)". The first message of a child taken out stays in that task as a message that can be sent again.
- **Claude Code launch arguments:** The 15 session tools also go into `--allowedTools`, with the task suggestion and
  settings tools, `read_terminal`, `list_task_runs` and `show_widget` (`AgentToolServerLaunch.claudeAllowedTools`; no CLI card; for the
  calls that reach further, for `archive_task`, for each change to the sidebar's projects and for a task's first read of
  the personal agents, the app asks when the calling task runs at a level that asks). Codex and Antigravity ask about none
  of them (section 6, "Approvals"), so a call that asks has one card, Yardlet's.

### Terminal tool

The agent reads the task's own terminal tabs, the ones the person types in below the conversation (`TerminalToolCatalog`),
as the Claude app's `read_terminal` ("Runs nothing") and the Codex app's `read_thread_terminal` do. It types nothing,
starts no tab and runs nothing: running commands stays with the harness (Claude Code's Bash, Codex's command
execution). The tool is listed only while Settings › General › "Share the terminal with agents" is on (the default,
`TerminalSharingPreference`), for every task that has the session tools. Turning the setting off or on changes the
list of every running task through `tools/watch` (`MacAgentToolService` and `WindowsAgentToolService` observe the setting); a call made while it is
off is refused and reads nothing. Like the vault tool it is not in the fallback list built into the server
(`builtInTools`). The same setting adds Attach Selection to Message to the terminal's right-click menu and gives it ⌘⇧L,
Ctrl+Shift+L on Windows (the Claude app's "Attach selection as context" key), which add the selection to the task's message as a fenced block
under the tab's name (`TerminalSelectionText`). Shared or not, the menu has Copy, Paste, Select All and Clear, and ⌘K
clears the screen and scrollback while the terminal has the keyboard, as Terminal's does (`NativeTerminalView`).

| Tool | Arguments | Behavior |
|---|---|---|
| `read_terminal` | `tab` (optional, the number in the list it returns; the shown tab by default), `lines` (optional, 1 to 1,000, 200 by default) | Lists the calling task's terminal tabs (for a `run_agent` subagent, the task it runs in), each with its title, folder and state ("a command is running" when a program other than the shell holds the terminal, "at its prompt", "exited (code)", "not started"), then the last `lines` lines of the tab, with rows the terminal wrapped joined and blank rows at the end left out. A task with no tab gets "This task has no terminal tab open." Keys and tokens a command printed are hidden as the browser tools hide them (`CredentialText`, while Settings hides them). Read-only, no card |

### Settings tools

The agent reads Yardlet's settings and changes one when the person asks in the conversation, so they need not find the
switch in Settings (`SettingsToolCatalog`). Both tools are listed with the session tools, for every task that has them.
They answer from the catalog Settings draws from (`YardletSettingCatalog`): each setting's id, section, symbol, title,
the lines under it and its tooltip in the person's language, its values, where the value lives, and whether a change
asks every time. Settings › General draws its rows from it under their headings (App, Tasks, Terminal: each
General setting names its heading), Settings › Browser draws its rows from it too, and the switches of the other
sections take their words from it, so a setting added to Settings is added there and the tools list it.

| Tool | Arguments | Behavior |
|---|---|---|
| `list_settings` | none | JSON `{settings:[{id, section, title, help, kind, value, choices, asksThePerson}], note}` in Settings' order. `help` is the lines under the title and the tooltip, as Settings shows them. `kind` is `switch` (value `on` or `off`), `choice` (one of `choices`, each `{value, title, detail}`) or `color` (an opaque sRGB `#RRGGBB` or `default`). Only what Settings shows now is listed: a row that shows while another is on (the memory saver's level, New mail (`off`, `favorites` or `all` for every account, `per_account` while they differ), the remote's "Connect from outside" and "Keep this Mac awake on power") while it is, and a setting of an object this copy of Yardlet lacks (the vault in a test, the lid helper in a development build, Sparkle's checks outside a public build) not at all. `asksThePerson` is whether `update_setting` waits for the card in this caller. Read-only |
| `update_setting` | `id` (an id from `list_settings`, or the title as Settings shows it), `value` (one of its values or their words; a switch also takes `true` and `false`) | Changes it where its Settings control changes it: a switch or choice kept in Yardlet's preferences is written to the key the app reads, as the control's own storage writes it, and one kept by an app object goes through the same call as its control (`RemoteControlService.setEnabled`, `VaultCenter.setHidesCredentials`, `CLIUpdateCenter.setAutoUpdate` and so on), so turning something off leaves behind what the switch leaves. The first line of the result is `Changed the Yardlet setting “‹title›” from “‹old›” to “‹new›” (settingId: ‹id›).`, then its help. Refused before any card, changing nothing: an id no setting has (`not_found`), a value outside its set (`invalid_arguments`, with `values`), and a setting Settings does not show now (`refused`, naming the switch it shows under). The value it already has answers "already …; nothing changed." |

- The Mac appearance settings validate color changes against the saved palette before writing. A refusal lists each failing pair with its measured and required contrast (docs/DESIGN_SYSTEM.md, "Custom appearance").
- **Who asks:** a setting that lowers a protection or reaches sign-ins, remote access, what agents may use or kept data
  asks on the calling task's approval card every time, whatever the task's permissions: agent browser tools, sharing the
  terminal, hide keys and tokens, suggest pages on new tabs (off removes each task's saved pages), keep the
  screen unlocked, keep tasks working with the lid closed (a helper macOS has to allow), Yardlet instructions, the daily
  evaluation (it shows task excerpts to other models, and off removes its records), claude.ai account connectors, the
  password manager, addresses and cards, allowing remote connections, connecting from outside, and CLI automatic updates
  (off drops what Yardlet kept for going back). Any other setting asks only where the caller asks
  (`sessionToolAsksPerson`): a task that runs without asking changes it without a card. The card is "Change “‹title›”?"
  with "Settings › ‹section›", "‹old› → ‹new›" and the setting's help; declined, nothing changes (`refused`, `no`).
  Turning off "Hide keys and tokens" asks Touch ID or the login password after the card, as the switch does; declined
  there, the result says the setting is still on.
- **Not settings here:** signing in and out and the account lists, connectors and their sign-ins, saved passwords and
  cards, pairing and removing devices, the instruction text, a harness's runtime and CLI version, and the system's
  notification permission stay in Settings.
- **Conversation and record:** a call whose result begins as above is drawn as one row where it happened (a gear, the
  setting, "‹old› → ‹new›", and Open, which shows its section in Settings), and the row stays when the turn folds. The
  phone shows it as a tool line "Changed setting: ‹title›". Yardlet keeps no separate log: the call and its result stay in
  the task's conversation as its harness records them.
- **Who else asks:** Claude Code gets both in `--allowedTools`, so the CLI shows no card of its own. Codex asks about
  neither (`default_tools_approval_mode` `approve`), and Antigravity's card for them is answered at once (section 6,
  "Approvals"), so `update_setting` has one card, Yardlet's.

### Scheduled-task tools

The agent creates, reads, changes and deletes the person's scheduled tasks, and runs them now (`ScheduleToolCatalog`).
The names and `cronExpression`, `fireAt`, `prompt`, `enabled` and `limit` are the same as in the `scheduled-tasks`
server of the Claude app, and the rest follow the shape of Yardlet's schedules.
The annotations are `openWorldHint: false` like the other Yardlet tools, and `readOnlyHint: true` for the two that read.
There is no `_meta` `anthropic/alwaysLoad` (behind Claude Code's tool search, as in the Claude app). The descriptions say only what each tool does, in under 300 characters (the Claude app
descriptions' "Use this when…" and "Go ahead and call it…" are not carried over). Inputs have `additionalProperties: false`.
Times in results are ISO 8601 in the Mac's time zone (with the offset).

| Tool | Arguments | Behavior |
|---|---|---|
| `create_scheduled_task` | `prompt` (required, 32,000 characters), `name`, `cronExpression` (five fields in local time: a minute at one or more hours every day or on some weekdays, such as `55 9-17/2 * * 1-5`, one schedule that runs at each of those hours; or every N hours where N divides 24) or `fireAt` (one is required; both are refused), `continueTaskId` (`self` or a task ID: each run is that task's next message), `harness`, `project` (a name or folder), `chat` (true is the schedule window's "Chat (no project)", not together with `project`; false puts a chat schedule in the calling task's folder), `useWorktree`, `topLevel` (true makes a top-level task with no parent, false a task under the calling task), `model`, `effort`, `permissionMode` (the Claude app's six values, and Codex's own, as for `create_task`) | Creates it at once. The first line is `Scheduled task "{name}" created in Yardlet (scheduleId: {UUID}).`, followed by `**Schedule:**`/`**Will run once at:**`, `**Next run:**` and `**Each run:**`, and the sentence "runs while Yardlet is open; a run missed while it was closed runs once, within 7 days" (the shape of the Claude app's answer). A failure is `Nothing was created: …`. A schedule the calling task already made and has on, with the same name, prompt, trigger and place for its runs, is not made again: the first line is `Scheduled task "{name}" is already in Yardlet (scheduleId: {UUID}): …` over the same lines, so a call made again after its answer was lost, or two calls on one card, leave one schedule |
| `list_scheduled_tasks` | `includeFinished` (true also lists the one-offs that already ran), `scheduleId` (only that schedule, finished or not, with its whole prompt) | `{scheduledTasks, finishedNotListed, note}`, in the order of Scheduled tasks: the schedules that will run, soonest first, then those that are off (paused, or stopped by themselves), then, with `includeFinished`, the one-offs that ran, the latest first. Each entry: `scheduleId`, `name`, `schedule` (an English summary), `cronExpression` (when it can be converted back; times at one minute list their hours, `55 9,11,13 * * 1,2,3,4,5`), `fireAt`, `enabled`, `nextRunAt`, `lastRunAt`, `stoppedBecause`, `eachRun`, `continuesTaskId`, `harness`, `folder`, `project`, `useWorktree`, `nestedUnderTaskId` (absent for a top-level task), `model`, `effort`, `permissionMode` and `prompt`. A listing of several cuts a prompt after 200 characters and ends it in "…", and `note` then says that `scheduleId` gives it whole and that a cut prompt is not one to send back (the Claude app's list gives a cut description and the path of the task's file instead of the prompt). `finishedNotListed` counts the one-offs left out. In a task that asks (a read-only one included), a listing gives no `prompt` for another project's schedule (one whose new tasks start in another project or a folder outside the caller's, or whose runs continue another project's task, archived or not), nor for one Yardlet cannot place: a schedule of chats, or one continuing a task no longer there, unless the calling task made it or its runs nest under or continue the caller. `note` says so; reading that schedule by its `scheduleId` asks first on Yardlet's card ("Read another project's scheduled task"), as `read_task` does for another project's task. With none at all, "No scheduled tasks in Yardlet." |
| `update_scheduled_task` | `scheduleId` (required), the arguments of creation, `enabled` | Changes only what is given. `cronExpression` and `fireAt` replace each other (counting from now), the arguments for where it runs are laid over that schedule (switching to a new task uses the calling task's folder), `enabled: false` pauses and `true` resumes (and also clears why it was turned off). With a new time and `enabled: false`, the schedule takes the time and stays paused; `enabled: true` alone is refused for a one-off that ran or whose time passed. Refused when nothing is given. `Scheduled task "…" (scheduleId: …) updated: {changes}.` |
| `delete_scheduled_task` | `scheduleId` (required) | Deletes it. The tasks its runs made stay |
| `run_scheduled_task` | `scheduleId` (required) | The same as Run now on the Scheduled tasks screen (`ScheduledTaskCenter.runNow`). Manual runs skip a busy target and do not consume or enqueue a scheduled slot. Answers with the ID of the task it started (or continued); when the previous run is still working, that it skipped; when the start failed, the reason as an error |
| `list_task_runs` | `scheduleId` (required), `limit` (10 by default, at most 50; the Claude app's values) | `{scheduleId, totalRuns, runs:[{at, scheduledFor, trigger(scheduled·missed·manual), outcome(started·deferred·expired·skipped·failed), skipReason, failure, taskId, taskTitle, taskLink}]}` (`taskLink` as the session tools' `link`) |

- **Values left empty (taken from the calling task, as the Claude app fills `cwd` and `notifySessionId` from the
  session):** the harness, the folder (for a worktree task the original folder, the Claude app's `originCwd`), the
  project, the account (only for the same harness; otherwise, at run time, that harness's new task account), and runs
  nested under the calling task (`parentTaskID`; top level with `topLevel: true`). Model and effort are the
  harness defaults (the Claude app does not pass them either). Permissions carry over, as in the Claude app, only when
  the calling Claude Code task is in Auto or bypass permissions mode; a caller in plan mode makes runs in plan mode;
  otherwise the default mode. On another harness the caller's level carries over in that harness's terms,
  as for `create_task`: a caller that runs without asking makes Codex runs with Full access and Claude Code runs in
  bypassPermissions, one that reads only makes them read only, and any other leaves the default. A Codex schedule saved without a permission starts in Ask for approval.
- **No freer than the caller:** a schedule's Claude Code mode, whether `permissionMode` names it or the schedule already
  has it when an agent rewrites its prompt or moves it, may be no freer than the calling task's own (plan, then the
  default and dontAsk, acceptEdits, auto, bypassPermissions; a caller on another harness counts as acceptEdits, or plan
  when it reads only). A Codex schedule's permission may be no freer than the caller's on the same scale (Approve for me
  from a caller in auto or bypassPermissions, or a Codex task on Approve for me or Full access; Full access only from a
  caller that runs without asking). A caller that reads only schedules new tasks only on Claude Code and Codex. A run
  sits where the schedule places it, under the task that made it or at the top level, and a schedule whose runs would go
  under a task at level 3 is refused, as `create_task` refuses such a task (**Limits** under "Session tools").
- **What a run sends:** a prompt an agent wrote, by creating the schedule or changing its prompt, reaches each run as
  that task's message, in the envelope `send_message_to_task` uses ("this task's own schedule" when it continues the task
  itself). A prompt the person wrote in Scheduled tasks goes as written, wherever an agent moves it. A prompt from an
  agent may not be a slash command.
- **Who asks (as in the two apps):** Claude Code: `list_task_runs` and `list_scheduled_tasks` go in `--allowedTools`
  (they change nothing, and Yardlet asks before giving another project's schedule whole), and the CLI asks for the
  four that change things as for other tools (a request card in Manual and Accept edits, the
  CLI classifier in Auto, no question with bypass permissions). The card for the four that change things is "Allow
  Claude to create the scheduled task “…”?" with the schedule, where it runs (the project or folder and the task the call
  names), its mode and the instructions, and it offers no "Always allow". Where the CLI did not ask (Claude Code in
  Auto, a call inside `run_yardlet_script`, Codex, Antigravity and the other harnesses), each of the four asks on
  Yardlet's card instead ("Allow this task to create the scheduled task “…”?", with the same lines; section 6,
  "Approvals"): Codex does not ask about them, and Antigravity's own card for them is answered at once. That one card is the call's only one:
  it names where the runs go (another project or folder, or the task they continue, by its title) and the mode the runs
  use (its new tasks' mode, or the mode of the task they continue, `ScheduleToolApproval.continuedTask`), so a schedule
  whose runs do more without asking than the caller may shows that mode before it is made, run, retimed, resumed or
  deleted. A task that runs without asking is not asked. A
  task a schedule started is asked as any task in its permission mode is: in bypass permissions it creates,
  changes and deletes other schedules without a card, and a schedule it creates gets the notification below. The
  Claude app asks such an `unattended` session in every mode; Yardlet does not, since the person chose that mode for the
  schedule's runs and a card raised while nobody is there would stop the run. Such a task is one a run
  started as a new task: each run keeps whether it started its task or continued one, so a task a run only continued
  stays the person's, also after the schedule's runs start new tasks (a run recorded without this counts as continued when
  its task is the one new runs nest under, the one the schedule continues, or one another of its runs also went to, so a
  schedule moved from continuing one task to another leaves the first the person's).
  That task cannot run a schedule or delete the schedule that started it (the Claude app's refusal wording). A schedule
  created without a card gets the notification "{harness} scheduled a task: “{name}”" / "Its runs will use {mode} mode."
  (the Claude app's "Claude scheduled a task"), {mode} being a new task's own permission in its harness's words (Full
  access for a Codex run), and the card names it the same way.
- **Conversation:** A call recognized by "created in Yardlet (scheduleId: " on the first line of its result shows a
  one-line row instead of the tool line (a clock, the name, schedule · next run, and Open → that schedule in Scheduled
  tasks), and the row stays in collapsed turns too. The row reads the schedule each time it is drawn, so it shows a
  pause, a change or a deletion (for a deletion "Deleted", with no Open). `mcp__scheduled-tasks__create_scheduled_task`
  in a conversation imported from the Claude app stays a tool line.
- **Not included (the Claude app has them):** `taskId` (a kebab-case ID the agent makes up; Yardlet uses a UUID),
  `description`, `title` (Yardlet's `name`), `notifyOnCompletion` (a notice to the calling session each time a run ends;
  in Yardlet that would be a new turn of that task, so it is left out), manual-only schedules (no trigger), SKILL.md
  files, random delay, and cron schedules such as monthly ones. Result rows for changes and deletions.

A scheduled run that continues a task and finds it busy is recorded as `deferred`, not consumed, for a
one-time `fireAt` schedule and a repeating one alike. Two schedules that continue the same task therefore
both run when their times come together: the second waits for the first one's turn to end.
The scheduler looks again when that task's turn ends (`ScheduledTaskCenter.taskMayBeFree`), and once a minute while
Yardlet is open, including after a restart.
It uses the normal idle-task send path: running turns, approval waits, edits, queued follow-ups,
account changes and another app holding the task still prevent delivery. A pending one-time run becomes
`expired` 24 hours after the scheduled moment, even if the task has just become available, and the schedule
stops. A pending repeating run ends when the schedule's next run is due or 24 hours pass, whichever comes
first (`ScheduleRunPolicy.deferralDeadline`): it is recorded as `skipped` with the busy target as its reason,
the schedule stays on, and the next run goes ahead on its own, so a late slot never runs next to the one
after it. Manual runs, and runs whose previous new task is still working, still skip.
Pausing cancels pending delivery; changing the trigger or destination removes the pending record. A
successful retry replaces that record with `started` and trigger `missed`.

A slot is used up when the run is about to send its message or create its task
(`ScheduledTaskCenter.claimStartingSlot`), not when the run begins: if Yardlet quits while a run is still
preparing (moving the task to an account with room, for example), the slot runs at the next launch, and a
run interrupted after that point does not send again. The used slot is on disk before anything is sent or made. A
one-off whose slot was used but which left no run was cut off there: at the next launch it turns off with a failed run
marked `isCutOff`, shown as "Cut off: Yardlet closed while it was starting", not as one whose time passed. A run that
Yardlet's closing cuts short before that point
records nothing (no failure, no used slot), and no other run starts while Yardlet closes. Deleting a schedule while its
run prepares calls that run off.

## 3. Injection per harness

`AppModel.attach` passes the server just before a session starts or resumes, and for a Codex fork `forkAttachedSession`
(the attached-session branch of `AppModel.branch`) passes it just before the fork, through
`HarnessAgentToolConfiguring.setAgentToolServer`. The YHP wrappers on the product path
(`YHPProviderCompatibilityAdapter`, `YHPCodexCompatibilityAdapter`) hand it to the adapter they wrap through the shared
`WrappedAdapterLaunchFacets` (a check pins this, so that new features do not stop at the wrapper).

| Harness | Path | Form | Evidence |
|---|---|---|---|
| Claude Code | The launch argument `--mcp-config <file>` (at the very end, because the option takes several values). Just before it, `--allowedTools` with `mcp__yardlet__spawn_task` and `mcp__yardlet__dismiss_task` (the two tools that only show a chip, without a permission card; the Claude app also puts them in `allowedTools`), the session tools, the settings tools, `read_terminal` (while the terminal is not shared the server does not list it and the name allows nothing), `list_task_runs` and `list_scheduled_tasks` of the scheduled-task tools, `show_widget`, the wrappers `run_yardlet_script`, `call_yardlet_tool` and `browser_batch`, whose calls Yardlet weighs itself (section 6, "Approvals"), the tool search `search_yardlet_tools`, and `simulator_list`, `simulator_screenshot` and `simulator_snapshot`, which see only a device the person let the task use (docs/SIMULATOR.md, "Agent tools"), the browser tools that read, scroll, resize or open a blank tab, and `browser_navigate`, which Yardlet asks about by site (section 6, "Approvals") (`AgentToolServerLaunch.claudeAllowedTools`), and the task's connector tools that Yardlet weighs: Google's, and every other one marked read-only (`additionalClaudeAllowedToolNames`) | `{"mcpServers":{"yardlet":{"type":"stdio","command","args","env"}}}`. The file is a 0600 file in a 0700 folder (so the token does not show in the process list). `--strict-mcp-config` is not used, so the user's servers stay as they are | `--mcp-config <configs...>` and `--strict-mcp-config` are in the CLI's `--help`. The control request `mcp_status` reports `yardlet: connected`, and `mcp_call` calls a tool (section 7) |
| Codex | `config` of `thread/start`, `thread/resume` and `thread/fork` | `{"mcp_servers":{"yardlet":{"command","args","env","tool_timeout_sec":1800,"default_tools_approval_mode":"approve","tools":{…}}}}`. Yardlet weighs its connectors' calls and most of its own tools' calls itself (section 6, "Approvals"), so Codex asks about none of them (`approve`); the tools that act in a page or on a device keep Codex's own rule (`tools.<name>.approval_mode` `auto`): the task's approval setting and the tool's annotations decide (`AgentToolHarnessApproval.askedByHarness`). A fork gets the new task's token | In the App Server's schema (`app-server generate-json-schema --experimental`) all three requests take `config` (`additionalProperties: true`). Codex merges it into the user's configuration, so a user server in the same home stays connected beside `yardlet` (`mcpServerStatus/list`; a nested object and the dot notation `mcp_servers.yardlet` behave the same), and `mcpServer/tool/call` calls a tool (section 7). `thread/resume` was checked only by its request body, because a thread with no turn has no rollout |
| ACP (OpenCode, Antigravity, Kimi, Grok, Hermes, Kiro) | `mcpServers` of `session/new`, `session/load` and `session/fork`; for Antigravity also `_meta.antigravity.eagerMcpServers` with the task's server name (`ACPProtocol.antigravityMeta`) | `{"name":"yardlet","command","args":[],"env":[{"name","value"}]}`; for Antigravity the name is the task's own `yardlet_<8 hex>`, since one `agy acp` process names every session's servers in one pool (docs/CONNECTORS.md, "Antigravity") | ACP makes stdio MCP mandatory. The server is not added when `agentCapabilities.mcpCapabilities` of `initialize` has `stdio: false` or is `false`. OpenCode starts the server through `session/new` and sends `initialize` and `tools/list`. OpenCode (2.4.1) gives the servers a session brings to every session in the same folder on its process, and a later `yardlet` there replaces the earlier one, token included, until the process ends; so a task never opens a session in a folder where another task opened one on the same `opencode acp` process, and goes to another process instead (`ACPProtocol.sharesMCPServersInFolder`). Folders are told apart by their real path (`ACPProtocol.folderKey`), since OpenCode registers a loaded session's servers under the spelling it saved the session with. Tasks in different folders still share one process. Antigravity (`agy acp`, which Yardlet runs from 1.4.11, `AntigravityTransport.acpMinimum`) starts the server through `session/new` too and sends `initialize` and `tools/list` after a `server/discover` request; it does not save the server in `mcp_config.json`, but keeps each tool's schema under `~/.gemini/antigravity-cli/mcp/<server>/` as it does for its own servers |
| Pi | The launch argument `-e <file>`: an extension Yardlet writes for the task in its own private folder (`pi-<task>.cjs`, 0600 in the 0700 folder of section 4) that calls `pi.registerMcpServer("yardlet", …)`. It carries the token, so it is kept only while that Pi process runs (`switch_session` loads it again) and deleted when the process stops, its start fails or the task's tools are released | `{"command","args","env"}`, the shape of an `mcp.json` server, with no `exposure`, so Pi's default applies: the tools are reached from Pi's `codemode` scripts and are not declared to the model. Each `env` value goes with `$` written `$$` and a leading `!` written `$!`, since Pi would otherwise read a variable or a command there. The extension is CommonJS: Pi's loader (jiti) keeps a transpiled copy of an ES module, token included, in the system's temporary folder. A Pi without `registerMcpServer` (before 0.99) loads it and runs without the server | Pi documents `-e` as applying to the current process only and an extension's registrations as unsaved ("Registrations are not saved", docs/extensions.md), and a server of the same name in the person's `mcp.json` takes precedence. Checked with Pi 1.6.1 in RPC mode without a model: `/mcp` reports `yardlet: connected` with the task's tools, `switch_session` (Yardlet's resume) rebuilds the runtime and connects the server again, Pi's own folder (`~/.pi`) holds the same files with and without the extension, and no server process is left after Pi exits |
| Muse, Cursor | none | Not added (no route: `AgentToolInjectionRoute` is nil), and no token is issued | Muse Code 1.4.25 grants MSP's `sessionMcp` capability and accepts `config.mcpServers` on `session/start`, but withholds those servers: none starts, before or after a turn, and the switch that admits them (`admitSessionMcpServers`) is "not served by this host". Cursor's print mode, which Yardlet runs, has no per-session MCP field. A plugin folder passed with `--plugin-dir` (2026.11.13) starts its `mcp.json` server for that run without asking and without writing the person's settings, but print mode refuses every call to it ("User rejected MCP"): it denies each call that no allow list (the team's, or `permissions.allow` in the person's `cli-config.json`) or `--force` permits, and a `beforeMCPExecution` hook answering allow does not change that, since Cursor applies only a hook's deny. Its `agent acp` takes `mcpServers` per session but keeps its conversations apart from the CLI's (`~/.cursor/acp-sessions/`), so a task started in print mode could not be resumed there |

A bot's session gets the same server through `HarnessBotRunner`, from `AgentToolBroker.agentToolServer(forBot:)`.
It lists only the two bot tools and is described in docs/BOTS.md, "Memories and promises".

For Codex 0.152.0 and later, Yardlet also sets `tools.update_plan.enabled=true` on the task's thread so Codex can
publish steps to the checklist above the composer. Yardlet checks the active account and folder with `config/read`
on start, resume and fork. An explicit setting (including `false` in `config.toml`) takes precedence. If Codex
cannot report the configuration, Yardlet leaves the plan setting alone. This also works without a Yardlet MCP server.

## 4. Local connection (IPC)

- App: each injection makes sure `$TMPDIR/Yardlet-tools-<pid>/tools.sock` listens. It opens it the first time, and again
  at the same path when its file is gone (the system may clear old files from the temporary folder), so every task's
  server reaches it again. The folder is 0700 (when it already
  exists, its owner and permissions are checked and narrowed), the socket is 0600, and each connection is checked with
  `getpeereid` for the same user. When the app ends it removes them, and at start it removes the folders of processes
  that ended. The path must be short (`sun_path` is 104 bytes), so it uses the PID instead of the bundle ID.
- On Windows the endpoint is a named pipe, `\\.\pipe\Yardlet-tools-<pid>-<random>`, with the same framing
  (`Sources/YardletAgentTools/Platform/WindowsNamedPipe.swift`). The app creates its first instance with
  `FILE_FLAG_FIRST_PIPE_INSTANCE`, so a name another program already holds fails instead of being shared, and every
  instance with a security descriptor that grants access to the app's user alone and `PIPE_REJECT_REMOTE_CLIENTS`. Once
  a caller connects, the app creates the next instance before it answers, so the name never goes away between calls. The
  caller's process comes from `GetNamedPipeClientProcessId`, and `yardlet-mcp.exe` checks with
  `GetNamedPipeServerProcessId` that the pipe it opened is held by the process `YARDLET_TOOLS_APP_PID` names before it
  sends the token; it opens the pipe at the identification level, so the app cannot act as its caller. The app's
  private folder is `%TEMP%\Yardlet-tools-<pid>`; folders of runs that ended are removed at start, as on the Mac, and
  once a day the copies of uploaded files that are a day old and whose tab is closed (`BrowserGivenFiles`). A
  process runs under a task's harness when its parents, read from a process snapshot, reach that harness's process,
  each parent started before its child (`WindowsProcessAncestry`), so a parent ID Windows has given to a newer process
  does not count.
- Server: the environment variables `YARDLET_TOOLS_SOCKET`, `YARDLET_TOOLS_TOKEN` (a 256-bit random value per task, kept
  while the app runs), `YARDLET_TOOLS_SESSION` (the task ID) and `YARDLET_TOOLS_APP_PID` (the app run's process ID). Each call is one request and one answer on one
  connection, framed as a 4-byte length + JSON. When the request's `method` is `tools/list`, the app returns that task's
  tool list and its fingerprint (`{"tools": [...], "fingerprint": "…"}`); otherwise it returns the tool call result. The
  MCP content items and `structuredContent` of connector results pass through as they are.
- When `method` is `tools/watch` (`arguments.fingerprint` is the fingerprint of the list the client
  has), the app answers `{"changed": true}` when that task's list differs from the fingerprint and the task is between
  turns; otherwise it holds the request for up to 60 seconds and answers `{"changed": false}`. The server announces
  `listChanged: true` in `initialize`, and when it gets an answer that the list changed, it sends
  `notifications/tools/list_changed` to the client. It starts asking 3 seconds after the client first gets the list. The
  protocol and the results per harness are in "Tool lists of running tasks" in [CONNECTORS](CONNECTORS.md).
- The app runs a call only when both the token and the task ID match (constant-time comparison) and the process that
  connected (`LOCAL_PEERPID`) runs under the harness process Yardlet started for that task: a Claude Code task's own
  process (with the task's terminals), any Codex App Server for a Codex task, Yardlet itself for an ACP harness or Pi
  (`AppModel.agentToolHarnessProcesses`). When a task is archived or deleted, the app revokes its token and closes all
  of that task's tabs.
- When nothing answers at the socket, a tool call says whether the Yardlet that started the server has quit (its
  `YARDLET_TOOLS_APP_PID` is gone) or still runs with the connection gone, which starting or resuming a task in Yardlet
  connects again; a server without the variable says either. When `YARDLET_TOOLS_APP_PID` has already exited (or the
  running app answers that the task's token was released), `yardlet-mcp` omits duplicate instructions, answers
  `tools/list` with an empty list instead of falling back to `builtInTools`, and exits cleanly so a harness that replays
  saved MCP server specs on resume does not attach a stale duplicate server alongside the current run's. A call that
  went out and got no answer in time, or whose
  connection closed first, may have run there: its error says that the outcome is unknown (`outcome_unknown`). For a
  server started without the environment variables, "Yardlet did not start this MCP server…"; for a build without CEF,
  "no browser engine…". Each comes back as a tool error.
- During a tool call, `ProcessInfo.beginActivity(.userInitiated, .latencyCritical)` keeps App Nap off (so that wait
  timers do not stretch to seconds while the window is in the background).

## 5. Code locations

| Location | Contents | Layer |
|---|---|---|
| `Sources/YardletAgentTools/` | MCP server (initialize, list, call, errors, protocol version negotiation), tool list and schemas, IPC messages and framing | Engine (Foundation only) |
| `Sources/YardletAgentTools/Platform/UnixDomainSocket.swift` | Socket listener and client | POSIX |
| `Sources/YardletAgentTools/Platform/WindowsNamedPipe.swift` | Named pipe listener and client with the same framing | Windows |
| `Sources/YardletMCP/main.swift` | The `yardlet-mcp` executable | |
| `Sources/NativeHarnessClient/AgentTools/` | Injection forms, the token broker (split into browser tools and connector tools), tools → CDP, snapshot, keys, tabs and dialogs | Engine |
| `Sources/NativeHarnessClient/AgentTools/BrowserAgentNetwork.swift` | `BrowserNetworkLog`: a tab's network record, in-flight XHR and fetch for `networkIdle`, address scrubbing | Engine |
| `Sources/NativeHarnessClient/AgentTools/BrowserAgentReach.swift` | What the page is asked before `browser_click` clicks and `browser_type` types | Engine |
| `Sources/NativeHarnessClient/AgentTools/BrowserAgentLayout.swift` | Element boxes from `DOMSnapshot.captureSnapshot` for `viewportOnly` and `annotate`, frames placed in page coordinates, the cue the panel's cursor draws | Engine |
| `Sources/NativeHarnessClient/Platform/macOS/AgentTools/MacAgentToolService.swift` | Bundle path, socket, host connection, App Nap | macOS |
| `Sources/NativeHarnessClient/Platform/Windows/WindowsAgentToolService.swift` | `yardlet-mcp.exe` beside the app, the pipe, the caller's process check | Windows |
| `Sources/NativeHarnessClient/Platform/macOS/AgentTools/BrowserScreenshotMarks.swift` | The boxes and reference badges `annotate` draws on a screenshot | macOS |
| `Sources/NativeHarnessClient/Platform/Windows/WindowsScreenshotMarks.swift` | The same, with GDI+ | Windows |
| `Sources/YardletAgentTools/TaskSuggestionToolCatalog.swift` | Definitions of `spawn_task` and `dismiss_task`, ID format, result sentences | Engine (Foundation only) |
| `Sources/YardletAgentTools/WidgetToolCatalog.swift` | Definition of `show_widget`, its limits and result sentence | Engine (Foundation only) |
| `Sources/NativeHarnessClient/Domain/TaskSuggestions.swift`, `AppModel+TaskSuggestions.swift` | Argument checks and answers, per-task outcome storage (`TaskSuggestionStore`), a draft's suggestion source, start records and parent links | Engine |
| `Sources/NativeHarnessClient/Presentation/Conversation/ConversationTaskSuggestionProjection.swift` | Calls per harness → chips | Engine |
| `Sources/NativeHarnessClient/Views/Conversation/Cards/TaskSuggestionCard.swift` | Chip view | macOS UI |
| `Sources/YardletAgentTools/VaultToolCatalog.swift` | Definition of `browser_fill_credential` | Engine (Foundation only) |
| `Sources/YardletAgentTools/TerminalToolCatalog.swift` | Definition of `read_terminal` | Engine (Foundation only) |
| `Sources/YardletAgentTools/SimulatorToolCatalog.swift` | Definitions of the simulator tools and their limits | Engine (Foundation only) |
| `Sources/NativeHarnessClient/AgentTools/SimulatorAgentTools.swift`, `Simulator/SimulatorApprovals.swift`, `Simulator/SimulatorDeviceDriving.swift` | The simulator tools' checks, approvals and results, and the platform-neutral device driver they call | Engine |
| `Sources/NativeHarnessClient/Platform/macOS/Simulator/MacIOSSimulatorDriver.swift` | The iOS simulators' screenshots and input through the simulator host, and their clipboard through `simctl` | macOS |
| `Sources/NativeHarnessClient/AppModel+TerminalTool.swift` | `read_terminal`'s answer and `TerminalSharingPreference` | Engine |
| `Sources/YardletAgentTools/SettingsToolCatalog.swift` | Definitions of `list_settings` and `update_setting`, the change's result line | Engine (Foundation only) |
| `Sources/NativeHarnessClient/Domain/YardletSettings.swift` | Settings' sections and the settings catalog (`YardletSettingCatalog`) its rows and the tools read | Engine |
| `Sources/NativeHarnessClient/AppModel+SettingsTools.swift` | The tools' answers, cards and the app's objects they change | Engine |
| `Sources/NativeHarnessClient/Views/Conversation/Cards/SettingChangedRow.swift` | The change's row in the conversation | macOS UI |
| `Sources/NativeHarnessClient/Vault/` | Item and secret models, TOTP (RFC 6238), site matching (Public Suffix List), vault decisions and usage log (`VaultCenter`), passkey registration, CSV import | Engine |
| `Sources/NativeHarnessClient/AgentTools/BrowserAgentVault.swift`, `BrowserAgentVaultPasskey.swift` | Filling, clearing and masking, page scripts on the person's side (watching for saves, filling from the key button), virtual authenticator | Engine |
| `Sources/NativeHarnessClient/Platform/macOS/Vault/` | Keychain storage, Touch ID, HMAC (CryptoKit), team signature check, screen lock | macOS |

`EnginePortabilityTests` also checks `YardletAgentTools` as engine code (except `Platform/`).

## 6. Security and limits

- Another process of the same user can read the token from the server's environment variables or the Claude settings
  file, so a call must also come from under the task's harness process (section 4).
- Tool approval belongs to the harness (Claude's `can_use_tool` card, Codex's own policy). Yardlet asks on its own
  card only where this document says so: a `file:` address outside the task's folders, the session, settings and
  scheduled-task tools' cards, a simulator tool's first use of a device ([SIMULATOR](SIMULATOR.md), "Agent tools"),
  the vault's Touch ID, and the approvals below.

### Approvals

Yardlet weighs each call where the tool runs (`AgentToolBroker+Approvals`), not by the name the harness saw, so a call
made inside `run_yardlet_script`, `call_yardlet_tool`, `call_connector_tool`, `call_simulator_tool` or `browser_batch` is weighed as the same
direct call would be.

- **Read-only tasks** (Claude Code's and Antigravity's Plan, Codex's read-only) run only what changes nothing: the
  read-only tools, `browser_scroll` and `browser_resize`, `run_agent` and `create_task` (which run read-only too), and
  the wrappers, whose calls are weighed one by one. Anything else, including `browser_navigate`, `browser_tab_new` and
  every connector tool not marked `readOnlyHint: true`, is refused.
- **Reading and viewing the task's own tabs** asks nothing in any task: `browser_tab_list`, `browser_snapshot`,
  `browser_screenshot`, `browser_console_messages`, `browser_network_requests` and `browser_wait_for`, and `browser_scroll`, `browser_resize` and
  `browser_tab_new` (`AgentToolCatalog.unaskedTools`). Where a tab goes is asked about instead (below), and the tab the
  person is using, the agent's hold on a tab (docs/BROWSER_HOST.md) and the vault's masking of filled values stay as
  they are.
- **Tasks that ask** (every level below Bypass permissions, Full access or Antigravity's bypass; Claude Code's Auto
  included):
  - A connector's read asks once per service for the task ("Allow this task to read from Gmail?"); later reads from
    that service, direct or inside a wrapper, go without a card. Claude Code's CLI is told at launch to run the
    task's connector tools marked read-only without its own card (`--allowedTools`, with Google's tools, whose writes
    Google's server asks about: `AgentToolBroker.agentToolServer`), so a direct read gets this one card rather than one
    from the CLI for each tool name. A read-only tool listed only after the task started is still asked about on the
    CLI's card in Default or Accept edits, and that answer counts for its service.
  - Every connector write (any tool not marked read-only, Gmail's `create_draft` included), scheduled-task change and
    `browser_fill_credential` asks each time, with the mail draft or the call's input on the card and no lasting
    allow. Only a direct call from a Claude Code task in Default or Accept edits is left to the CLI's card, which then
    offers no "Always allow" either; Codex's card for these tools offers only "Allow once". A tool name
    Yardlet does not know to be read-only (a connector whose tools it has not listed yet) gets no lasting allow
    either. A Claude Code task in Don't ask is asked on Yardlet's card, since its CLI shows none.
  - A `browser_batch` holding any browser tool not marked read-only, other than the ones above that ask nothing and
    `browser_navigate` (so `click`, `type`, `press_key`, `select_option`, `evaluate`, `handle_dialog`, `file_upload`
    and the tab tools `tab_select` and `tab_close`), or a `browser_navigate` to a place not allowed yet, asks once, on
    one card listing those actions and, under "Not allowed in this task yet:", the places it goes. A card listing
    such actions offers Deny, Allow once and "Allow for this task", which lets the task's later batches act in a page
    without a card and also allows the card's places for the task when every one is a web site; a card listing only
    places offers "Allow ‹site› in this task" instead. A later batch still asks before a place not allowed yet. A
    batch of the others runs at once, and its navigations that card let through ask nothing more while it runs. One of
    those tools inside `run_yardlet_script` asks on Yardlet's card, as the harness would for the direct call, with the
    same three answers; "Allow for this task" from either card covers both. Allow once keeps nothing, and archiving or
    deleting the task forgets it (`AgentToolBroker.allowedBrowserActions`). `browser_fill_credential` is not a
    browser tool a batch runs and still asks each time.
  - Where the browser goes, and its downloads: see "Where the browser goes" below.
  - A task's first read of the person's personal agents (`list_personal_agents`, `read_personal_agent`,
    `read_personal_agent_thread`) asks once ("Allow this task to read your personal agents?"), a read-only task
    included; later reads go without a card. Calls made while a first read's card waits wait on it.
  - Each change to the sidebar's projects (`create_project`, `hide_project`, `show_project`) asks each time on
    Yardlet's card, naming the project and its folder; a call that would change nothing asks nothing.
  - Reading another project's scheduled task whole (`list_scheduled_tasks` with its `scheduleId`) asks each time.
  - None of these is also asked by Claude Code's CLI: the tools are in its `--allowedTools`.
  - A write's card leads with the account it acts in. A call that is cancelled while its card waits (a stopped
    turn, a stopped script) takes the card away and does nothing, whatever the answer.
  - **Nobody answering is not a refusal.** A card stays up for 10 minutes (`SessionToolPolicy.approvalTimeout`). A
    call waits on it within its deadline ("Call deadline" under "Session tools": 50 seconds for Antigravity and the other ACP
    harnesses). When the call can wait no longer, it answers that nobody has answered yet and how long the card stays
    up (`timed_out`, retry `later`, `unanswered: true`), and the card stays. The same call made again by the same
    task or subagent waits on that card, or takes the answer the person gave meanwhile, once (`SessionToolCenter
    .decide`). When the card's own time ends first, it goes, and the call says nobody answered in time. When a task's
    turn ends, every card its own calls put up goes: those left up, and those a call still waits on (a harness may run
    a call past its turn), which is answered no (`SessionToolCenter.refuseApprovals(of:)`). The cards of the task's
    running `run_agent` subagents stay; they go when the subagent ends. So does a card no call raised, such as one for a
    download the agent's act started (`askPersonOutsideCall`): it is the task's, and goes when a turn is stopped or the
    task goes. This holds for every card a tool call raises (`AgentToolBroker.unanswered`),
    Yardlet's session tool cards included.
  - Time a call inside `run_yardlet_script` waits on a card does not count against the script's `timeoutSeconds`;
    the script still ends by its call's deadline.
- The wrappers themselves are in Claude Code's `--allowedTools` and are listed with `readOnlyHint: true`, so no harness
  asks about the wrapper before Yardlet asks about what it does. So are the eight tools that ask nothing and
  `browser_navigate` (`AgentToolDefinition.weighedByYardlet`), so every harness shows the same one card, Yardlet's, for
  a navigation; a harness card that still asks about `browser_navigate` offers no lasting allow.
- **One card per call.** The tools Claude Code runs without its CLI's card, the scheduled-task changes and
  `browser_fill_credential` are weighed by Yardlet, and so are a connector's tools
  (`AgentToolHarnessApproval.weighedByYardlet`). Codex is told not to ask about them (section 3), and Antigravity's own
  card for such a call is answered at once with its narrowest allow, so the call has one card, Yardlet's, where it
  needs one. Antigravity names the tool in its card's title from the tool's own name (`Run mcp_yardlet_<hex>_<tool>`,
  ACP kind `other`), or calls it through `call_mcp_tool` (`ServerName`, `ToolName`, `Arguments`), which counts only
  for kind `other`, a title from the rule under "Widget tool" and Yardlet's `ServerName`; a title that is not that, another server, or a call whose input (or
  `Arguments`) holds anything the tool does not take beside `toolSummary`, keeps Antigravity's card
  (`AgentToolHarnessApproval.antigravityLazyCall`).
- **Browser tools that act in a page** (`click`, `type`, `press_key`, `select_option`, `evaluate`, `handle_dialog`,
  `file_upload`, `tab_select`, `tab_close`) still ask on the harness's card, which may allow them for the session or
  conversation but never for good: Claude Code's CLI rule is kept for the session instead of in a settings file, Codex
  offers "Allow this conversation" but no "Always allow", and Antigravity's card offers no `allow_always`.

### Where the browser goes

`browser_navigate` is weighed by where it goes, direct or inside a wrapper (`AgentToolBroker.allowsNavigation`,
`BrowserNavigationTarget`), in a task that asks:

- **Goes without a card:** `about:blank`; a `file:` address (one outside the task's folders asks on its own card, as
  section 2 says); a server the task itself listens on, at `http(s)://localhost:<port>`, `127.0.0.1:<port>`,
  `[::1]:<port>`, or `0.0.0.0:<port>` and `[::]:<port>`, which reach this Mac too (`BrowserSite.namesThisMac`), where a
  process of the task (or of the task a subagent runs for) listens on that port (`TaskResourceMonitor.servers(of:)`,
  sampled again once when the port is not there yet); and a site the person allowed for the task. A task's processes
  are those under its Claude Code CLI or its terminal, a Codex App Server's commands whose `CODEX_THREAD_ID` names
  its thread, and `agy acp`'s commands whose `ANTIGRAVITY_CONVERSATION_ID` names its conversation, with what they left
  to launchd (`TaskServerFinder`). The other ACP agents name no conversation in their commands' environment, so a
  server one of them starts asks as any other local port.
- **Asks:** any other web site, a local port no process of the task listens on, an address on the local network, and a
  `data:` address. The card, "Allow this task to open ‹site›?", offers Deny, Allow once and, for a web site, "Allow
  ‹site› in this task". A site is its scheme, host and port together (`BrowserSite`): allowing
  `https://docs.stripe.com` lets the task go anywhere on it without asking, and not to another port or to `http:`. What
  the person allowed lasts until the task is archived or deleted, and is kept in memory only. An address Chromium could
  read as another host than Foundation does (a backslash, a user name, `%` or a character outside ASCII before the
  path, a control character anywhere, or no `//` after the scheme) names no site: it asks each time and cannot be
  allowed for the task.
- **Redirects:** when the page lands somewhere other than the site asked for (another site, a `data:` address, or a file,
  weighed by the task's folders), that place is weighed as a navigation there, with "The page went on to ‹site›" on its
  card. Where it landed is read first from the browser's history (`Page.getNavigationHistory`), which answers while a
  dialog the page opened holds it, and again from the page once it loaded. Declined, a dialog it opened is dismissed, the
  tab goes to `about:blank` and the call fails. The request to the redirect's target has gone out by then; only the page
  it shows is kept from the agent.
- **Downloads:** a download the agent's act starts (`BrowserTab.downloadsAreAgents`: a click, typing, a navigation or
  a script after the person's last input, not a read) from a site asks once per site for the task, "Allow downloads
  from ‹site› in this task?", with the file's name (`AppModel.noteBrowserDownload`). Its site is the address the host
  reports the file came from after redirects (`BrowserDownload.url`, CEF's `GetURL`; a `blob:` address is its page's
  site), else the address the agent's last `browser_navigate` opened while the tab still shows it and the person has
  not used it, else the page the tab shows. One from a server the task listens on or from a file goes; one from no
  site (a `data:` page) asks each time. The download goes on while the card waits; declined, it is cancelled, and one
  that finished before the answer or before the cancel reached the host is moved to the Trash (`AgentDownloadChecks`).
  Allowing a site to be opened does not allow its downloads.
- A task that runs without asking is asked none of these.
- `archive_task`, `delete_scheduled_task` and `browser_tab_close` are listed with `destructiveHint: true`.
- `browser_evaluate` runs arbitrary JS in the page. There is no resident REPL like the Codex app's.
- The snapshot reads iframes (including those of other sites and the ones inside them) and shadow DOM (open and
  closed). When one frame does not answer within 5 seconds, only that frame is left out. Unnamed
  `generic` elements (a `div` with only a click handler) have no reference and must be handled by coordinates or with
  `browser_evaluate`. `browser_evaluate` (without a reference) runs only in the main frame. The password manager fills
  only fields of the main page (a reference in another site's frame is refused).
- The agent and the user use the same tab, so input at the same time gets mixed.
- **Tabs with no panel:** The host sends a Mach message for each new IOSurface, on the CEF UI thread that also carries
  DevTools messages. So that a tab no panel draws does not block that thread (and with it `Runtime.evaluate`,
  screenshots and file chooser events) once the port's queue fills:
  - Yardlet takes the surface as each frame event arrives, whether or not there is a panel.
  - The host sends without waiting (timeout 0; when the queue is full it drops only that frame).
  - The queue limit of the receiving port is raised.

  A session tab that has no panel and that the agent has not used for 60 seconds (`BrowserHostClient.agentVisibleWindow`)
  is reported to the engine as hidden, which stops its drawing. The next tool call (`noteAgentActivity`) first makes it
  visible again over the same connection, so the first call is not slow.
- The host log line `javascript_dialog_manager.cc:331 Default dialog implementation requires a parent window handle; canceling the JS dialog`
  appears once, at the page's next navigation after the host turns a user-gesture `window.open` called through CDP into
  the same tab. Yardlet's dialog handler is not called, and the navigation goes ahead (`docs/BROWSER_HOST.md`
  section 10).
- The console tool returns every message since the tab opened (those of earlier pages too).
- A file chooser that is not answered stays open, and meanwhile the page does not open a new one. Every result says so.
- Applying `config` on Codex `thread/resume` was not verified with the real CLI (a thread with no turns has no rollout
  and does not resume).
- The settings toggle does not change sessions that are already running. It applies once a session starts or resumes
  again.

## 7. QA (without a model turn)

In a DEBUG bundle, given `YARDLET_AGENT_TOOLS_QA=<file>`, the app writes the injection information (`command`, `env`)
for one fictional task to that file (0600) (`YARDLET_AGENT_TOOLS_QA_ROOT` is that task's folder). A script can use that
information to start `yardlet-mcp` directly and send JSON-RPC, or have Codex (`mcpServer/tool/call`) or Claude (the
`mcp_call` control request) call the tools with the same information. The QA app starts with a separate bundle ID, a
temporary home, `--ui-fixture=conversation` and `open -g` (`scripts/browser-host-qa/`).

On Windows `Windows/scripts/check-browser.ps1` runs the tools in the app on a page of its own
(`WinUI/QABrowserAgentCheck.swift`), without `yardlet-mcp`: reading, typing, clicking (also in a frame), a file chooser,
a dialog, screenshots, a phone's size, tabs and a batch.

What the checks cover:

- `yardlet-mcp` directly: the tool list; navigation, snapshot, input (reference click, text input + Enter, `Meta+a` →
  `Backspace`, `Tab`), select, scroll, screenshots (screen, element, full page in jpeg), console, evaluate, batch
  (success, and a stop at the first failure) and a wait timeout. The page's records show click, input and keydown as
  `isTrusted: true`. After navigating by a link, an old reference gives a stale error, and a forged token is refused.
- Dialogs: confirm (cancel → the page gets `false`), prompt (text input), other tools refused while one is open with the
  console still working, and a batch stopping at the dialog. File chooser: a file outside the task folder refused, and a
  file in the task folder received by the page. Host policy: an ftp link in the page reported in the result, a redirect
  to ftp an error, and direct navigation to `ftp:` refused before it reaches the host.
- Harnesses: Codex with an empty temporary `CODEX_HOME` (ephemeral thread `config` → `yardlet` connected in
  `mcpServerStatus/list`, and tool calls through `mcpServer/tool/call`), Claude Code with an empty temporary
  `CLAUDE_CONFIG_DIR` (`--mcp-config` → `mcp_status` connected, and tool calls through `mcp_call`), and an ACP agent
  with a temporary HOME (the server starts through `mcpServers` of `session/new`, receives the environment variables and
  sends `initialize` and `tools/list`).
- Browser use (`run-check.sh … --ui-fixture-browser-check-only=browser-use`, `BrowserHostBrowserUseQA`): on the QA
  server's `/viewport` (the size, device and color scheme the page sees, and a spot to press), `/frames` (open and
  closed shadow roots, a same-site iframe, and an iframe of another site with a same-site iframe inside it) and
  `/handoff` (a check only a person can pass): screen sizes, reading, clicking and typing inside frames and shadow
  roots, and handing a tab to the person and waiting. Checks land in `result.json`.
- The person's screen (`run-check.sh … --ui-fixture-browser-check-only=person-first`, `BrowserHostPersonFirstQA`):
  while the person uses a tab, the agent's new tab in front, navigation without a `tabId` and tab selection leave the
  panel as it is; a tool on the person's tab and the tab list say so; once the person stops, the panel follows the
  agent; and a chooser the agent's click opened waits in a bar and goes with `browser_file_upload`
  ([BROWSER_HOST](BROWSER_HOST.md) section 11). Unit test `BrowserAgentTabToolsTests.testThePanelStaysOnTheTabThePersonIsUsing`.
- Screenshots of tabs no panel shows (`run-check.sh … --ui-fixture-browser-check-only=screenshot
  --ui-fixture-browser-agent-visible=3`, `BrowserHostScreenshotQA`): each screenshot must come back with the page in it
  after the tab is scrolled, hidden, hidden under critical memory pressure, shown in the panel and the panel closed.
