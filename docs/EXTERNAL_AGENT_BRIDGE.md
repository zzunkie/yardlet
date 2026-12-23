# External agent bridge

The external agent bridge lets agents that run on the same computer but outside Yardlet, such as Claude Desktop,
Hermes or OpenClaw, read the person's Yardlet tasks and hand work to Yardlet through standard stdio MCP. It is
off by default and leaves nothing behind when it is turned off. The Mac and Windows apps have it; what Windows does
differently is in [On Windows](#on-windows).

## Turning it on

Settings → Connectors → External agents → "Let agents on this Mac use Yardlet". The switch is only in that
view: it is not a catalog setting, so `list_settings` and `update_setting` neither show nor change it, and a
remote host cannot change it either. Its preference is `YardletExternalAgentBridge` (default off).

While it is on, the same group shows an agent name field, the stdio command and an `mcpServers` JSON snippet to
copy, and "Rotate token". The command is the bundled helper with a name for the agent:

```
/Applications/Yardlet.app/Contents/Helpers/yardlet-mcp --external-client "Claude Desktop"
```

The snippet carries no token. `yardlet-mcp` reads the token itself on every call.

## Files

Turning the bridge on creates `~/.yardlet/external-agents/` (mode 0700) with:

- `token`: a new 256-bit token in hex, mode 0600, excluded from Time Machine backups.
- `bridge.sock`: the Unix domain socket Yardlet listens on, mode 0600.

Before it reads or writes the token, Yardlet checks that the folder is a real directory (not a symbolic link)
owned by the user with mode 0700, and refuses to turn on otherwise. Turning it on again or "Rotate token"
writes a new token to a fresh 0600 file in that folder and renames it over the old one, so readers never see
the file missing or half written. Yardlet starting with the bridge on keeps the token it finds, if it is 64 hex
characters in a 0600 file the user owns. Turning it off stops the listener and removes both files and
the folder. Quitting Yardlet while it is on removes the socket and keeps the token for the next launch.
`YARDLET_EXTERNAL_MCP_DIR` moves the folder, for tests and QA bundles; one Yardlet at a time serves the bridge.

## The helper

`yardlet-mcp --external-client <name>` runs the MCP server with a separate catalog
(`ExternalAgentToolCatalog`) and invoker (`ExternalAgentToolInvoker`), both in `Sources/YardletAgentTools/`.

- The name must be 1 to 40 ASCII letters, digits, spaces or `- _ . ( )` after trimming, so it cannot carry
  newlines, control, combining or direction characters, quotes or arrows into the approval card. The helper exits with status 64 on
  any other name, and Yardlet refuses calls whose name does not pass the same check.
- The token comes from `YARDLET_EXTERNAL_MCP_TOKEN`, else the file at `YARDLET_EXTERNAL_MCP_TOKEN_FILE`, else
  `token` in the bridge folder. Reading it on every call means a rotated token reaches agents that use the file
  without restarting them.
- `tools/list` asks Yardlet. With the bridge off or Yardlet not running it lists no tools, and every call
  answers that the bridge is off. The helper polls every 10 seconds and sends `notifications/tools/list_changed`
  when the list changes, so turning the bridge on or off reaches a connected client.

## Security contract

The bridge treats every external agent as untrusted input that may itself be carrying an indirect prompt
injection. Three layers hold on the Yardlet side, in `Sources/NativeHarnessClient/AgentTools/ExternalAgentBridge.swift`;
the helper's own checks are only a convenience.

**Connection.** The listener accepts only peers with the same user ID (`getpeereid`), then compares the token in
constant time. The bridge refuses a call when it is off, when the token does not match, or when the client name
fails the name check; the token is checked before anything else in the call is read. If the agent hangs up
while its call is still running, for example while its card waits, or sends anything after its one request,
Yardlet cancels the call and withdraws the card. Turning the bridge off, turning it on again and rotating the token each start a new
generation: its pending approvals are denied, a read that began in an earlier generation gets no result, and a
write runs only if the generation is unchanged once it is allowed; a write already running then finishes.

**Layer 1: indirect delegation only.** External agents get exactly five tools: `list_projects`, `list_tasks`
and `read_task` to read, and `create_task` and `send_message_to_task` to delegate. The allowlist holds on both
`tools/list` and `tools/call` on the Yardlet side. Browser, Mac, simulator, terminal, vault, settings, schedule,
connector, Code Mode, `run_agent`, `archive_task` and project tools are never reachable. Each tool's schema is
narrower than the task version, and an argument outside it (such as `permissionMode`, `account`, `wait` or
`parent_task_id`) is refused rather than ignored. Hidden projects and their tasks are left out: `list_projects` does not list
them, and `read_task` and `send_message_to_task` answer exactly as for a task that does not exist, whether
given a whole id or the start of one. `list_tasks` covers
every shown project. `create_task` always starts a top-level task with that harness's standard permissions, on
the harness New Task uses unless one is named: a chat with no project, or, when `project` is given, in the
primary folder of a project shown in the sidebar, named by its name, folder or id. Any other folder is refused.

**Layer 2: Allow once or Deny.** Every `create_task` and `send_message_to_task` first checks its arguments
(text present, not a slash command, the target task or shown project exists, the model and effort fit the
harness), then waits for the person. Before looking anything up it checks that the agent still has room to ask,
so a full queue tells it nothing about the folders or tasks it names. The card
shows the agent's name, the target task (and that it runs without asking, when it does) or the project, harness
and any model or effort, the start of the message, and that it is denied automatically after 30 minutes. The card's
text drops control, direction and other format characters, keeps at most one blank line in a row, and says how
many characters it cut from a long message. What the card shows is what runs: the harness, the project (by id)
and the target task are fixed when the card is made, and a project hidden while the card waits is refused. It offers only Allow once and Deny: there is no Always allow, and nothing is
remembered. A denial, the 30-minute expiry, turning the bridge off or rotating the token all deny it. One agent
can have at most five requests waiting, and all agents together ten. The card appears as an alert in the main window, which waits 0.6 seconds after any card closes (answered, expired
or withdrawn) before showing the next, so a click meant for one card cannot land on the next, and as a system
notification while Permission requests notifications are on; the notification is withdrawn once the card is
answered. The receiving task sees the message as sent by an external agent the person connected
(`TaskMessage.Relation.external`), which the person allowed to be delivered but did not type and which is not
their approval for anything it asks.

**Layer 3: secret scrubbing.** Every result leaving the bridge passes once, off the main thread, through
`BrowserAgentScrub` with credential hiding forced on: vault values filled in the last 30 minutes,
`CredentialText.scrub` (API keys, bearer tokens, JWTs, private key blocks and the like) and `VaultSetupText.scrub`
(`otpauth://` setup secrets), regardless of the Hide keys and tokens setting.

## On Windows

The switch reads "Let agents on this PC use Yardlet", in the same place. The command names
`%LOCALAPPDATA%\YardletApp\current\yardlet-mcp.exe`, which stays where it is when Yardlet updates. A part that
needs quotes gets double quotes.

- **Folder.** `%USERPROFILE%\.yardlet\external-agents\` belongs to the user and has an access list that names the user
  alone and takes nothing from the folder above it. `WindowsPrivateFolder` makes it that way, puts the list back when it
  finds another one, and refuses a junction, a link or a folder someone else owns. `token` and `bridge.pipe` are written
  beside their place with the same list and moved over the old file. A token is kept across launches only while its
  owner and list are still the user's alone.
- **Connection.** Yardlet listens on a named pipe instead of a socket. The pipe gets a new, random name each time the
  bridge opens, and `bridge.pipe` holds that name, so nobody can take the name beforehand. The pipe refuses other
  computers, and its access list names the user alone, which also keeps out apps that run in a sandbox of their own.
- **The helper checks who listens.** Pipe names can be listed by everyone on the computer, so after a crash another
  account could open a pipe with the name left in `bridge.pipe` and wait for the token. Before the helper sends anything
  it reads the pipe's owner and leaves when that is not the user. It also ignores a name that is not one of Yardlet's.
- **Hanging up** or sending anything after the one request withdraws the card, as on the Mac.
- **The card** is a dialog in the main window. Windows shows one dialog at a time, so while another one is open the card
  waits for it. Clicking the notification brings Yardlet to the front.

## Code and tests

- Catalog, name check, paths and invoker: `Sources/YardletAgentTools/ExternalAgentToolCatalog.swift`.
- Helper entry: `Sources/YardletMCP/main.swift`.
- Hang-up detection: `UnixSocketListener(cancelsOnHangUp:)` in `Sources/YardletAgentTools/Platform/UnixDomainSocket.swift`,
  on for this listener only (a dispatch read source on the connection, closed before the socket is); the task tool
listener keeps running calls whose client left.
- Bridge, token file, approvals and scrubbing: `Sources/NativeHarnessClient/AgentTools/ExternalAgentBridge.swift`;
  wiring on macOS: `MacAgentToolService.makeExternalAgentBridge`.
- Task tools for an external caller: `Sources/NativeHarnessClient/AppModel+ExternalAgents.swift`, which runs the
  same `list_tasks`, `read_task`, `send_message_to_task` and `create_task` code as tasks do with a
  `SessionToolCaller` whose `externalClient` is set.
- Settings view: `Sources/NativeHarnessClient/Views/AppShell/ExternalAgentBridgeSettings.swift`; card:
  `MainWindow`.
- Windows: `Sources/YardletAgentTools/Platform/WindowsExternalAgentPipe.swift` and `WindowsPrivateFolder.swift`,
  `WindowsAgentToolService.makeExternalAgentBridge`, `WinUI/ExternalAgentSettings.swift` and
  `WinUI/ExternalAgentApprovals.swift`; tests: `WindowsExternalAgentTests`.
- Tests: `ExternalAgentBridgeTests` and `SessionToolTests.testExternalAgentsReadEveryProjectAndStartOnlyTopLevelChats`.
