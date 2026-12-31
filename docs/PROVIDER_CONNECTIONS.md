# Harness, model provider and account connections

Yardlet shows the remaining usage of several accounts and lets the person choose the account for each task, for every
harness rather than one provider. Harness connections are kept apart from model provider authentication, and each harness is
connected only through the paths it actually supports. No arbitrary model proxy and no OAuth token conversion or
copying are added.

The screen flow is in [ACCOUNT_SELECTION_UX.md](ACCOUNT_SELECTION_UX.md).

## What the user does

- In **Settings › Harness Accounts → Add account** (the sidebar's account menu opens this section too), the user connects a
  separate account, or points to an existing CLI account folder in the advanced settings. Existing sign-ins appear in
  the same list, and the name and folder are optional. A new folder is created and the harness's official sign-in and
  provider setup opens. A new Claude folder keeps only the sign-in's own files and links the rest to the default folder
  ("Account folder shape, finding sign-ins and removing accounts" below); other harnesses' new folders start empty. The
  CLI keeps owning secret values.
- In **Choose account** next to the project and harness of a new task, the user chooses after seeing the remaining
  limits and reset times. The choice is kept with the draft, and the account binding is fixed just before submission.
  When more than one of the harness's accounts is in automatic assignment, the menu starts with **Automatic**, chosen
  until the person chooses an account: the task then starts on the account `AccountRouting.pick` picks when it is sent,
  after the same check of the readings an agent's child task gets, and a line above the composer's controls names the
  account and why ("work@example.com · Chosen automatically · 5 hour limit 88% remaining · Resets 3:00 PM"), before sending
  and while the task starts. The task's hover card keeps the reason. An account the person chooses stands until they
  choose Automatic again. A task started from the phone follows the same choice. **Choose the account for new tasks
  automatically** in Settings › Harness Accounts turns Automatic off; the menu is then as it was without it, and only that
  setting is kept.
- Resuming, forking and side chats of a task use the saved account environment together with the native session ID.
  Changing the default account for new tasks does not change the account of existing tasks.
- In a Claude Code task, **Settings › Account** in the session rail lists the current account and the accounts it can
  switch to, with their last reported limits. When there are no alternatives, **Manage accounts** opens Settings ›
  Harness Accounts. **Choose account** in the task menu opens the account sheet. Both switch only to an account
  whose `projects` folder resolves to the same conversation history folder, including the default login
  (`TaskAccountSwitch.defaultClaudeCode`) when its `projects` folder matches. The session ID and history location stay
  the same and no file is moved or copied. Session Switch account folders have this structure (`projects` and the like link to `~/.claude`, and only the sign-in is kept
  per account). If the CLI of the target account does not confirm the sign-in in `auth status`, the switch does not
  happen. After the switch it reconnects with the same session ID.
- A saved native Codex task offers the same controls for other signed-in homes. See "Switching a Codex
  thread" below. Only a person's explicit choice can transfer the thread. Automatic task moves and moving
  all tasks before removing a login remain limited to Claude Code.
- An account chosen while the task is in a turn or waiting for approval takes effect when that turn ends
  (`AppModel.chooseAccount`), since switching closes the task's CLI. Until then the task keeps working where it is, a
  line above the composer says "Moving to <account> after this turn" with **Cancel**, the rail menu offers **Cancel
  account change**, and the send key queues what the person sends (the key that sends the other way, ⌘Return by
  default, still delivers it at Claude's next step). Once the turn has ended (finished, stopped or failed), the switch
  waits for what moving an account's tasks waits for ("Removing an account" below), except that the messages and shell output Yardlet holds go after the switch instead,
  on the new account. An account chosen for a task in no
  turn takes effect at once only when nothing of that holds the task; otherwise it waits the same way. While something
  keeps it waiting, the line names it (`AccountMoveBlocker`): "Moving to <account> when its background work ends", or
  when its shell command ends, the agents it runs finish, the message on its way is delivered, its request is
  answered, the message being edited is done, or another change under way ends. A message the person sends then waits
  too, as do one from another task and a schedule's run (`TaskContinuationCoordinator.holdUntilAccountMoves`). A move
  Yardlet chose itself ("Moving tasks to an account with room" below) is different: it never holds up the person.
  Background work lives in the task's CLI and goes on after a turn a limit or an error ended, as after any other: when
  that CLI closes first (a limit card's Continue with another account switched the idle task at once, say, or it
  exited), what ran in it shows as stopped (`AppModel.detachRuntime`, `ClaudeSessionProjection.processEnded`), so the
  waiting switch goes ahead and the messages follow (`ClaudeUsageLimitAppModelTests.testWhatWaitsForAMoveGoesOnceTheRuntimeRunningItsBackgroundWorkCloses`).
  A switch refused then (the target
  signed out, or no longer sharing the history) says why above the composer, as an immediate one does, and what was
  queued for the new account waits paused until the person resumes it. The choice is not kept across a quit. The
  Claude app has the same notice for a task that moves to another computer ("Moving to {place} after this turn"); for
  accounts it keeps one account for the whole app and lets a switch go ahead, keeping working sessions of the previous
  account running out of the list, and Codex also keeps one account for all threads. Evidence: the strings and code in
  their app bundles.
- When usage is not published, it is shown as not available. Short-term and long-term limits are shown separately,
  not combined, and a limit without a number is not turned into 0.
- A login that cannot work says so before anything is sent ("Signing in when a login is missing" below): the account
  row and the chip read "Not signed in", and the new-task screen offers **Sign in** above the composer's controls.

## Support boundaries

| Harness | Model supply path | Extra account environment | Remaining limits | Changing the account of an existing task |
|---|---|---|---|---|
| Codex | The default OpenAI service or a provider set in the CLI | CODEX_HOME | primary/secondary of the account the App Server publishes | Copy the rollout and resume the same thread in the chosen home |
| Claude Code | The default Anthropic service or a provider set in the CLI | CLAUDE_CONFIG_DIR | 5-hour, weekly and per-model weekly limits from the CLI `get_usage` control request | Choose among accounts that share the same history folder |
| Pi | A separate model provider | PI_CODING_AGENT_DIR, provider choice | Not shown when the CLI does not publish it | Choose the environment in a new task |
| OpenCode | A separate model provider | Per-account XDG data/config/state/cache | The existing CLI lookup boundary | Choose the environment in a new task |
| Hermes Agent | A separate model provider | HERMES_HOME | No safe structured lookup | Choose the environment in a new task |
| Kimi Code | Its own service or a provider set in the CLI | KIMI_CODE_HOME | Not shown; the CLI publishes none | Choose the environment in a new task |
| Grok Build | Its own service | GROK_HOME | Monthly credits and on-demand spending from `grok usage --json`, read only while Grok's background service already runs | Choose the environment in a new task |
| Kiro CLI | Its own service | None | Not shown; `whoami` publishes none | Sign out and sign in with the CLI |
| Other harnesses | The default or external provider settings that the CLI owns | Keep the existing connection | Only public lookups verified before | No extra paths are made up |

An extra account environment is offered only where the CLI officially moves its sign-in and its history together
("Which CLIs can keep a second account" below).

Gemini CLI, Gajae Code, Oh My Pi and Deep Agents Code are no longer built in (`HarnessKind.retired`): their saved
tasks still load under their identifiers, and Yardlet's own settings for them are dropped. Choosing a Google model
provider in another harness such as Pi is separate from the removed Gemini CLI entry.

For OpenCode, Yardlet opens the terminal for both the provider picker in `auth login` and the saved credential picker in `auth logout`.
In a separate account folder, `auth login`, `auth list` and `auth logout` get `--standalone` when the CLI's `auth --help`
lists it (OpenCode 2.4): without it they reach the background service of the default folder, which listens on a fixed
local port, and stop after about 15 seconds. The default folder keeps that service, and `opencode acp` takes no such flag. For Pi, it
looks up the provider that the user specifies or that is set in Pi's own settings.json. Without a setting, it does not
assume ChatGPT as the default provider. The default Pi connection and adding a new Pi account choose the provider
first. Pi's authentication method choice screen is also recognized as waiting for input.
Pi's explicit provider sign-in keeps the existing
`auth check --provider … --json --no-refresh` completion detection and the guard against cancellation and late replies.
Antigravity CLI uses `agy acp --login` when the selected CLI lists that option. Older versions open their login
method picker, where Yardlet confirms the default Google OAuth choice. The console shows the browser handoff
while `agy` signs in. For an older CLI that stays in chat, Yardlet checks authentication once a second.
When the login command exits successfully, Yardlet checks the stored sign-in. If the CLI still reports a signed-out
account, the console stays open with its CLI details available. A confirmed sign-in returns to the task or account
list while the quota reading runs in the background. The
console's terminal keeps its size while the CLI details are hidden, since a full-screen picker such as `agy`'s draws
nothing in a terminal one row tall.

## Storage and process contract

`~/.yardlet/provider-connections.json` stores only the name, harness, provider ID, account folder and selector. Tokens
and API keys are never read or copied. The file uses atomic write and 0600 permissions, and a failed read never
overwrites the original file. A new account folder is 0700.

`account-snapshots.json` in the same folder holds the latest lookup results, so the account list shows
them as soon as it opens. For each connection ID (`native:<harness>` for the default sign-in) it keeps only whether the
account is signed in or needs subscription payment (`signedIn`/`signedOut`/`paymentRequired`), the account name, organization and plan line that the CLI reported, the
limit rows (name, used ratio, display text, reset time and kind of evidence) and the lookup time. It keeps no tokens,
credentials, account folder paths, CLI output or per-task token usage. It uses atomic write and 0600, encoded and
written off the main thread with Yardlet's other small state files (`StateFileWriter`); a Claude session's limit
report that changes no row writes nothing. When it cannot be read, it starts empty and the next lookup writes it anew. When a lookup confirms sign-in or sign-out, the entry is
rewritten, and when action is needed (a missing folder and the like), it is removed. When a lookup cannot finish
(time-out, error), the screen keeps the last sign-in value but marks it "Couldn't refresh", and when there is no
runtime, it shows that state as is. A sign-in remembered from the last run is not a candidate for automatically
replacing the default account of new tasks (`replaceSignedOutDefaultSelection`). Only what this run confirmed is used.
The account chip in the new task composer uses the account name remembered with a signed-in state in the same file. So
the name stays visible while the next run checks again. This name is for display only and has nothing to do with
binding, selection or credentials. Before the check, with no remembered name, it shows "Checking account…".

Reading and checking have one owner, `ProviderConnectionStore`. It holds the values of the default
sign-ins and saved accounts, `AccountReadingStatus` and the checking indicator, and the account screen
(`AccountCenterModel`) handles only the sign-in console. A check starts only through
`check(defaultsOf:savedOf:connectionIDs:policy:checkUsage:runtimeSelections:)`.
- If a check of the same account (`native:<harness>` for the default sign-in, the connection ID for a saved account)
  is already running, no new CLI process starts; it waits for that check.
- There is one freshness rule: a value that a check in this run confirmed as "current" within the last minute is not
  checked again when the list opens (`ifStale`). Values remembered from the last run and "Couldn't refresh" values are
  always checked again. The refresh button (`refresh`) checks again even when the value is fresh, but joins a check
  that is running.
- After the sign-in console ends or the runtime changes (`restart`), the answers of checks started before are
  discarded and a new check runs. Only the answers of checks or reads started later (Codex account notifications, the
  Pi and Antigravity sign-in checks) stay on screen.
- The Codex default sign-in is read in the same environment as the app's Codex tasks (`CodexEnvironmentManager`). The
  Codex account notification monitor runs on a single App Server, only while the account screen is open.

SQLite's nullable `connection_binding` preserves `SessionRecord.connection`. A null value in past tasks keeps the
existing native/yardlet scope meaning. Importing native history does not treat tasks with a different provider ID,
scope or account binding as the same task. If a registered folder has disappeared, it does not fall back to the default
account.

A separate environment does not receive the parent process's model API keys, OAuth overrides or model routing
overrides. HOME and the general development tool environment are kept. A provider adapter can be configured in the
harness's own settings, but Yardlet does not guarantee an arbitrary provider connection for an arbitrary engine.
Existing tasks are not moved to another account folder, and native conversations are not duplicated.

Each harness has one runtime that reads its accounts and starts its tasks, new and saved. Unless the person chose
one, it is the newest version among the installs on this Mac; a runtime the person chose is kept, and Settings ›
CLI Updates offers a newer install found elsewhere. Installs are looked for in the desktop apps' bundles and where the
person's shell would find them, not only in Yardlet's own `PATH`, which has only the system's folders when Yardlet
opens from the Dock: `~/.local/bin`, the package managers' folders (bun, Volta, Cargo, Deno, `~/.npm-global/bin`,
pnpm, asdf's and mise's shims, each Node version of nvm), Claude Code's older `~/.claude/local`, Homebrew,
`/usr/local/bin`, the `PATH` the login shell sets (`LoginShellPath`, read in the background at launch, which
`findNewest()` waits for) and the system. `--version`, status checks and limit reads run with the same `PATH`, so a CLI
installed as a Node script finds `node`. The same account can see different models depending on the
runtime's version: the App Server's `model/list` answered one user's older Codex without the GPT-6.1 models. The
versions are read off the main thread at launch, only for installs that changed since the last launch; until then the
choice rests on the versions read before. The window and the task list do not wait for the read, but the launch's
work that starts a runtime does (work a quit cut off, scheduled tasks, following the Claude app's and Codex's lists),
so it neither starts an older install nor keeps that install's App Server for the session. A task records the
runtime it last started with, as a record only: it is not run and does not become the harness's choice
(docs/NATIVE_SESSION_STORAGE.md, "Runtime paths"). Choosing a runtime with Choose…
under Runtime and connection details checks the accounts again with `restart`.

Claude Code's Bypass permissions still has a safety check: the CLI holds a shell command that removes a top-level
folder, or one it cannot read well enough to rule that out (such as zsh's `${(f)NAME}`). For the Claude app, which it
knows by `CLAUDE_CODE_ENTRYPOINT=claude-desktop`, it refuses such a command at once and tells Claude how to go on. Any
other client gets a `can_use_tool` request, which would leave a task that asks nothing waiting for the person. In the
bypass, Yardlet refuses it the same way (`ClaudeProtocol.bypassRefusal`): a request with `classifier_approvable` false,
the reason type `safetyCheck` or `subcommandResults`, and no `matched_ask_rule`. It never allows one, and keeps its own
entrypoint. A command that one of the person's own `ask` rules names still shows its card, as do all requests in the
other modes.

Two things an agent leaves out until the person answers a question in its terminal program are told in the task, as a
notice above the work of the turn that is running. `ToldNotices` keeps what each of the last 500 tasks and notices was
told. Bots, side chats and `run_agent` subagents get neither.

- **Codex hooks nobody reviewed.** After the first message to a thread that was started or resumed, Yardlet asks the App
  Server's `hooks/list` for the task's folder, beside the turn and without holding it back. Enabled hooks whose
  `trustStatus` is `untrusted` or `modified` are counted (`CodexSkippedHooks`). The notice comes again only when their
  keys or hashes change. A Codex without the method says nothing.
- **A project's allow rules in a folder Claude Code doesn't trust.** The CLI writes "Ignoring 2 permissions.allow entries
  from .claude/settings.json: this workspace has not been trusted…" to stderr. `ClaudeProcessTransport` looks at each
  stderr line, cut at 4,096 bytes, while the program runs (`ClaudeFolderTrust`). The notice comes once per task, and not
  while the task bypasses permissions. The CLI keeps the trust in the `.claude.json` of its config folder, which
  accounts don't share, so the notice names the folder of an added account. Yardlet doesn't write the trust into the
  CLI's own settings.

Switching accounts rechecks the binding and task state, closes that handle and resumes with the same provider session
ID. Other tasks' handles and drafts stay. A closed ACP transport is not reused.

## Installing a harness CLI

A harness that is not installed shows **Install…** on its row under Settings › Harnesses and in Runtime under its
Runtime and connection details. The button is left out for a remote host's harnesses (that Mac installs its own), when
account management is off, and for legacy harnesses such as Cursor Agent, which Yardlet does not recommend for new
setups.

**Install…** opens a sheet that shows the exact command before anything runs. When Homebrew is on this Mac and the vendor
documents a Homebrew package, the sheet offers Homebrew first and the official installer next; without Homebrew it offers
the official installer. **Installation guide** opens the harness's own page. Nothing runs until **Install**. The command
then runs in the sign-in console's terminal (`AccountLoginController`, operation `.install`), shown open, so the person
sees its output, answers its prompts (a password for a Homebrew cask, say) and can **Cancel** it, which ends the whole
process tree.

While the console runs, Settings keeps its section: the sidebar, search and section keys wait, as Done does, since
leaving the section would end the installer. When the section changes after the console has ended, the console closes.

When the command exits with 0, Yardlet looks for runtimes again (`RuntimeSelectionStore.findNewest()`) and counts the
install only if it then finds the harness's executable. A runtime chosen earlier with Choose… whose file is gone goes back
to automatic first, so the new install can be picked. It then checks the harness's default account with `restart`,
the row and Runtime read Installed and Runtime ready, and the console offers the harness's sign-in action, which starts
the usual sign-in in the same console (a harness that connects a model provider returns to its page to choose one). A
non-zero exit, or an install whose executable is not found, reads "Installation could not be completed" with the
terminal output and **Installation guide**.

The commands are static constants in `CLIInstallCatalog`, taken from each vendor's install page; nothing the person types
or a CLI prints is put into them. A Homebrew package runs `brew install` directly; an installer script runs as
`/bin/bash -c "set -o pipefail; curl -fsSL <url> | <shell>"`, so a failed download fails the install. The npm packages
some vendors also publish are not offered: each harness here has an official installer that needs only `curl`, and
the update path already follows npm installs made elsewhere ("CLI automatic updates" in Settings).

| Harness | Official installer | Homebrew |
|---|---|---|
| Codex | `curl -fsSL https://chatgpt.com/codex/install.sh \| sh` | `brew install --cask codex` |
| Claude Code | `curl -fsSL https://claude.ai/install.sh \| bash` | `brew install --cask claude-code` |
| Muse Code | `curl -fsSL https://dev.meta.ai/install.sh \| bash` | |
| OpenCode | `curl -fsSL https://opencode.ai/v2/install \| bash` | `brew install anomalyco/tap/opencode-v2` |
| Antigravity CLI | `curl -fsSL https://antigravity.google/cli/install.sh \| bash` | |
| Kimi Code | `curl -fsSL https://code.kimi.ai/kimi-code/install.sh \| bash` | |
| Grok Build | `curl -fsSL https://x.ai/cli/unified/install.sh \| bash` | |
| Hermes Agent | `curl -fsSL https://hermes-agent.nousresearch.com/install.sh \| bash` | |
| Kiro CLI | `curl -fsSL https://cli.kiro.dev/install \| bash` | `brew install --cask kiro-cli` |
| Pi | `curl -fsSL https://pi.dev/install.sh \| sh` | |

Sources: the Codex README, Claude Code's setup page, Muse Code's docs on dev.meta.ai, the OpenCode README, Antigravity's
CLI getting-started page, Kimi Code's getting-started guide, Grok Build's overview, the Hermes Agent README, Kiro's CLI
docs and pi.dev. Homebrew formulas that exist for other harnesses but that their vendors do not document are left out.
When a vendor changes its command, change the catalog and this table together.

### Installing on Windows

The Windows app offers each vendor's PowerShell installer, and WinGet as a second way where the vendor documents a
package there:

| Harness | Official installer | WinGet |
|---|---|---|
| Codex | `irm https://chatgpt.com/codex/install.ps1 \| iex` | |
| Claude Code | `irm https://claude.ai/install.ps1 \| iex` | `Anthropic.ClaudeCode` |
| Muse Code | `irm https://dev.meta.ai/install.ps1 \| iex` | |
| Antigravity CLI | `irm https://antigravity.google/cli/install.ps1 \| iex` | |
| Kimi Code | `irm https://code.kimi.ai/kimi-code/install.ps1 \| iex` | |
| Grok Build | `irm https://x.ai/cli/unified/install.ps1 \| iex` | |
| Hermes Agent | `irm https://hermes-agent.nousresearch.com/install.ps1 \| iex` | |
| Kiro CLI | `irm https://cli.kiro.dev/install.ps1 \| iex` | |
| Pi | `irm https://pi.dev/install.ps1 \| iex` | |

OpenCode and Cursor Agent have no installer script for Windows here, so their dialogs only open the guide. The
official installer comes first, since what WinGet installs waits for `winget upgrade` by default. WinGet's program is an
app execution alias, which Foundation reports as missing; the listing of `%LOCALAPPDATA%\Microsoft\WindowsApps` says
whether it is there.

The command runs in a terminal window of its own (`Platform/Windows/WindowsInstallConsole.swift`), where the installer's
questions are answered; closing the window stops it. The window closes by itself when the command succeeds and waits for
Enter when it fails, so that the error can be read. Once it has closed, Yardlet looks for runtimes again and counts the
install only when it finds the harness's program, as on the Mac.

## Which CLIs can keep a second account

A harness takes an extra account environment (`HarnessConnectionCapabilities.supportsSeparateHome`) only when its CLI
officially moves both its sign-in and its conversation history to another folder, so a task's session ID always lives in
the account folder it was saved in. Yardlet makes no other route: no Keychain items are renamed or swapped and no
credential is copied between folders. As the CLIs' documentation and these versions show:

| CLI | Official route | Where the sign-in is kept | History moves with it | Extra account |
|---|---|---|---|---|
| Kimi Code 0.36 | `KIMI_CODE_HOME` ("all Kimi Code data lands under the new path: config, sessions, logs, OAuth credentials", Kimi Code docs, "Data locations") | `credentials/<name>.json` in that folder | Yes, `sessions/` | Yes |
| Grok Build 1.0.70 | `GROK_HOME` ("Override config directory", its user guide, "Configuration") | `auth.json` in that folder | Yes, `sessions/` | Yes |
| OpenCode 1.19, Hermes Agent 0.21, Pi 0.84 | XDG folders, `HERMES_HOME`, `PI_CODING_AGENT_DIR` | A file in that folder | Yes | Yes (Hermes: a folder inside `~/.hermes` falls back to the default sign-in for providers it lacks, so Yardlet's folders are elsewhere) |
| Cursor Agent 2026.08 | `CURSOR_CONFIG_DIR` moves the settings and chats only | macOS Keychain items with fixed names (`cursor-access-token` and the like) | Chats only | No: two folders would share one sign-in |
| Antigravity CLI 1.4 | None documented | One OS keyring item (service `gemini`, account `antigravity`) | — | No |
| Muse Code 1.4 | None documented (the binary reads the XDG folders) | macOS Keychain by default, with a pointer file in the config folder; whether the item differs per folder is not known | With `XDG_DATA_HOME` | Not offered until two sign-ins are seen to stay apart |
| Kiro CLI 3.5.0 | `KIRO_HOME` (its settings guide says it moves "configuration, sign-ins, sessions, and agent state") | With `KIRO_HOME` set, 3.5.0 still makes `data.sqlite3`, which has its `auth_kv` table, in its own application support folder | `sessions/`, as the guide says | Not offered until two sign-ins are seen to stay apart |

Where no route exists, another account means signing out and signing in to the other one with the CLI. An extra Kimi
Code or Grok Build account starts in an empty folder of its own and keeps its own history, as a Codex account does:
its tasks do not move to another account, and automatic assignment leaves it out until the person includes it. In an
empty folder each CLI writes only there (checked with `kimi acp` and `grok agent stdio` answering `initialize` and an
empty `session/list`), and Grok Build updates itself only when run from that folder's own `bin/grok`, so no copy of the
runtime lands in an account folder. Titles, Grok Build's session details and its transcript repair read a task's
history in its account's folder (`ProviderSessionTitlePaths.forAccount`). Importing reads the chosen account's folder
too: the import list's `session/list` and the replay's `session/load` run in that account's environment, and the task
imported keeps that account ([NATIVE_SESSION_STORAGE.md](NATIVE_SESSION_STORAGE.md), "Importing conversations from
other apps").

## Duplicate sign-ins

When a harness has saved connections, the host compares their effective registrations with the default login before
requesting account usage. Within one harness the default slot has priority, followed by saved connections in
registration order. A saved destination of an already confirmed task move takes precedence over other saved slots,
including after relaunch. Saving a new name keeps the registration order. A second registration of the same principal stays visible in
**Settings › Harness Accounts** as **Duplicate sign-in**. New tasks use the first slot. Automatic assignment, usage
polling and model discovery skip the duplicate. The Personal agents reader checks the saved slot before obtaining
its Codex credential, including when its notification watch renews it. Signing in to another account in the same folder or removing a
registration causes Yardlet to compare the slots again. Removing the primary registration immediately promotes
one remaining slot and reads it. Other copies remain excluded throughout the check. A group of slots sharing a login
offers removal from the list, so signing out or deleting a shared folder cannot disturb the remaining registration. **Remove from List** keeps the folder, the sign-in, and all
existing task bindings. The existing task-move flow still requires compatible conversation storage and confirmation.

The comparison is host-local. The remote account row can carry the owning slot's Yardlet ID. Older peers can omit this field.
Two slots of the same harness with matching display names stay separate until the host establishes a match. Existing tasks keep their provider session ID and storage
scope, including when the user explicitly resumes a task under a duplicate binding. An independently running vendor
CLI can still use the sign-in in its own folder.

| Harness | Default and saved sign-in, history | What the host can compare before polling |
|---|---|---|
| Codex | The CLI owns file or OS credential storage under the effective `CODEX_HOME`. Rollouts and session state follow the home. | App Server `accountSession/list` with `refreshWorkspaceMetadata: false`. Only the active session's **user ID and selected workspace account ID together** identify a principal. An inactive membership, email or plan supplies no match. `account/read` and quota reads follow the comparison because they can renew a login. |
| Claude Code | The CLI owns OAuth in the config-specific macOS Keychain item or the CLI's credential file. History follows `CLAUDE_CONFIG_DIR/projects`, which can be shared. | `auth status --json` must report a current `claude.ai` login, an email and an **organization ID**. Personal and team organizations stay separate even with identical display names. A configured API key and an old name in `.claude.json` supply no OAuth identity. Only the eligible slot runs the usage control request. |
| Antigravity CLI | A single OS keyring login (`gemini` / `antigravity`) and CLI-owned history. | Every valid local binding runs against the same native slot. A legacy alias adds no quota reader. The CLI's account-check action and `usage` run on the default login. |
| Cursor Agent | Native sign-in uses fixed Keychain items on macOS. `CURSOR_CONFIG_DIR` can move chats without isolating sign-in. | One native slot. `status --format json` can name an email (`userInfo.email` in 2026.11) but supplies no second supported workspace binding. |
| Muse Code | Native sign-in uses the CLI's credential store and a config pointer on macOS. History follows its data directory. | One supported native slot. A saved alias never starts a second `usage --json` reader. |
| Kiro CLI | The CLI owns its sign-in database and session files. See the `KIRO_HOME` limitation above. | One supported native slot. `whoami` names the login (`Logged in with …`, or `Authenticated with API key`) and publishes no quota. |
| Pi | The selected provider's keys or OAuth record and sessions live under `PI_CODING_AGENT_DIR` (default `~/.pi/agent`). | The same effective directory **and provider selector** identify the same slot. `auth check --provider … --json --no-refresh` reports readiness. It supplies no comparable workspace principal across different directories. |
| OpenCode | Provider credentials are stored in its XDG data area. Connections isolate the XDG config, data, state and cache directories, including session storage. | Compare the effective directory set. `auth list` enumerates providers and credential types: OpenCode 1.x ends with `N credentials` and `N environment variables`; 2.4 prints one row per integration ending in `stored` or `environment`, or `No authenticated integrations`. Only stored rows count as signed in and allow sign-out. It cannot establish that two separately configured directories use the same person and workspace. |
| Hermes Agent | Provider credentials and history follow `HERMES_HOME` (default `~/.hermes`), with the provider fallback described above. | Compare the effective home. The account broker runs no provider refresh or usage probe. A pooled credential's provider name cannot identify its owner. |
| Kimi Code | Config, named credentials and sessions follow `KIMI_CODE_HOME` (default `~/.kimi-code`). | Compare the effective home. `provider list` reports configured providers and models, without an account/workspace identity or quota. |
| Grok Build | OAuth uses `GROK_HOME/auth.json` and sessions use the same home (default `~/.grok`). The default runtime can also receive an API key. | Compare the effective home. The broker checks file metadata or key presence; an `auth.json` holding only `{}`, which `grok logout` leaves behind, is signed out. While signed in and while its background service runs, Yardlet reads plan limits with `usage --json` (below). |

For directory-based comparisons, Yardlet resolves symbolic links and keeps a default environment with separate
credential or routing overrides out of the match. Different directories stay separate when the harness exposes no
account-and-workspace identity. Yardlet never compares credential values to identify a user. If a Codex or Claude
runtime cannot identify registrations safely, a saved slot that could overlap an unchecked login skips renewal-capable
background reads. Claude can still report local sign-in status. A subsequent successful comparison restores the normal
checks. The default login remains available.

## Signing in when a login is missing

The Claude app runs Claude Code with its own sign-in, which it hands to the CLI it starts as an environment variable and
keeps nowhere the CLI looks. Someone who only ever used the app has history in `~/.claude`, which Yardlet reads and
imports, and no Claude Code login, so the first turn would end in the CLI's "Not logged in · Please run /login". Yardlet
never reads or reuses the app's sign-in. It reads under `~/Library/Application Support/Claude` only: the session and
schedule lists, the scratch folders' path, and the bundled CLI it can run.

- **Before a turn.** `claude auth status` answers without a prompt, a turn or a token renewal. A login it reports as
  signed out reads "Not signed in" on its row and the chip (a login with no name is never shown as a working account:
  a default login reads by its state, "Default login" when it works but names no address). The new-task screen says what
  is needed and offers **Sign in**, the harness's own `claude auth login`. A Claude task on a login read as signed out
  reads it once more and, still signed out, fails at once with no CLI started (`AppModel.isSignedOut`,
  `HarnessSignInRequired`). The CLI waits for its MCP servers before its first turn, up to 30 seconds for one that
  does not answer, so a failure left to the turn would take that long to say the same. A stored login whose renewal
  the server would refuse still reads signed in, since only a renewal finds that out; the turn that tries it is
  refused, and the CLI then clears that login, so the check after the refusal reads it signed out.
- **Status checks.** A Claude check has 30 seconds. When it cannot finish, or names no address, the account comes from
  `oauthAccount` in the login's `.claude.json`, which needs no prompt; a CLI signed in with a key or a token from elsewhere
  has no account, so a name left there by an earlier sign-in is not used.
- **A turn the CLI refused.** A refusal only a sign-in fixes (`ProviderSignIn.asksToSignIn`) is one error card:
  Claude Code's that names `/login`, a screen tasks here do not have, or that starts "Failed to authenticate", as it
  words an expired or revoked login when run without a screen; Codex's that asks to sign in again; Antigravity CLI's
  ACP `auth_required`. Claude Code also sends its refusal as an answer, which is left out (`ClaudeSessionProjection`).
  The card offers **Sign in** and, when another signed-in account shares the task's history (`TaskAccountSwitch`),
  **Continue with** that account, which moves the task as the task menu does. Its details keep the CLI's words, the
  sidebar's help and the notification say the same as the card, and the account is read again. A key the CLI rejects
  ("Fix external API key") stays a plain error: a sign-in does not fix it.
- **A Claude subscription needs payment.** When a turn reports that Claude Code cannot use the subscription or that a
  payment is past due, Settings › Harness Accounts shows **Subscription payment required** beside the account's name
  and organization. New tasks and automatic assignment skip that account, even if its usage reads 0%. Yardlet remembers
  the refusal across launches and background sign-in checks. Refreshing the account list or signing in again lets a
  confirmed login try again. A successful turn on that account also clears the refusal. The error card keeps the CLI's
  billing link. When another signed-in account shares the conversation history, **Continue with another account**
  switches the task and asks Claude to continue the same conversation.
- **After a sign-in.** The first reading of a login as signed in after any other (`ProviderConnectionStore.onSignedIn`)
  makes it usable at once. A saved account replaces a default login that is signed out, or a Claude one that could not
  be confirmed, as the account new tasks start on; a choice the person made stands. A CLI that found no login keeps
  running on that answer, so each idle one on that login ends, on screen or not, and the task's next message resumes the
  same conversation (`AppModel.continueTasks`). Its provider ID, history and binding stay. A task that failed for the
  sign-in reads ready again. A task is not moved to another account without the person's click.
- **A login only the terminal has.** `claude` in a terminal can be signed in from something an app does not get: an API
  key or token a profile exports, or another `CLAUDE_CONFIG_DIR`, whose login is in its own Keychain item (the item name
  ends in a digest of the folder). Yardlet takes only `PATH` from the login shell, and the same read says, by name and
  without the value, which of `CLAUDE_CONFIG_DIR`, `CLAUDE_CODE_OAUTH_TOKEN`, `ANTHROPIC_API_KEY` and
  `ANTHROPIC_AUTH_TOKEN` it sets (`LoginShellPath.claudeSignInNames`). The signed-out line then says so. Nothing is copied.
- **An app opened by an agent.** `open` hands the calling shell's variables to the app, and an agent's session has
  its own. They are dropped at launch (`HostSessionEnvironment`): the `CLAUDE_CODE_*` family, which holds the Claude
  app's token, and the API key, token, base URL and headers that session runs with.
- **Renewals are not cut off.** A renewal gets a new refresh token and retires the old one, and Claude Code, told that a
  stored refresh token is dead, clears the login from the store every program on that login shares. So a CLI read for its
  limits is never stopped first: the end of its input ends it, also at the time limit, and only one still running 20
  seconds later is stopped (`ClaudeUsageProbe`). Title requests also allow 20 seconds to exit after timeout or cancellation. `auth status` contacts no server, so its time limit cuts nothing off.
- **What is recorded.** `~/.yardlet/logs/account-checks.log`, on Windows
  `%LOCALAPPDATA%\Yardlet\logs\account-checks.log` (one JSON object a line, 0600, the newest half kept past 512 KiB) records changes, failed checks and refused turns immediately. Each account gets at most one unchanged
  healthy status entry per hour while Yardlet runs. A status entry includes the login expiry when known, whether the
  usage probe failed, and the following diagnostics: the program, the config folder, state, exit code, how
  long it took, the CLI's `authMethod` and `apiProvider`, and for a login that was not found, whether its Keychain item
  exists (identity only, never its value) and the shell variables above by name. A failed check or refused turn also
  keeps the message Yardlet showed. The home folder, the user's name, mail addresses and long keys are left out of every
  entry (`ProblemReport.Redaction`), and nothing sends the file.

## Claude plan limit lookup

When a Claude account is signed in, Yardlet runs the official CLI in that account's environment with
`-p --input-format stream-json --output-format stream-json --verbose --strict-mcp-config` and sends only the
`initialize` and `get_usage` control requests. It looks up usage with Claude Code's own sign-in, there are no model
requests and no conversation history writes, and Yardlet does not handle tokens. It is the same method that Session
Switch 0.5.0 uses. Because the CLI treats the usage endpoint as nonessential traffic,
`CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC` is removed for this lookup only. It runs in an empty temporary folder, which
is deleted at the end. The response's `limits` rows (`session` for 5 hours, `weekly` for the week, per-model weekly when
`scope.model` is present) come first; without them, `five_hour`, `seven_day` and `model_scoped` are read. An unknown
group is not shown as a limit. After a failed lookup, Yardlet checks the login once more. A cleared login shows as
signed out immediately. A still-signed-in account keeps its last known quotas. Its account row shows a warning from
ten days before the expiry reported by `auth status`. A successful response with `rate_limits_available: false` (for example, an API key)
leaves the quota list empty and completes the check. A failed lookup with no prior quotas remains eligible for retry.

## Antigravity account and plan limit lookup

Yardlet reads Antigravity CLI's sign-in with `AGY_CLI_CDE_AUTH_ACTION=check agy`
(`HarnessAccountBroker.antigravityAuthSnapshot`). Signed in, `agy` checks its stored login without starting a model turn or
opening a browser, prints `Already authenticated as <email>.` (or `Already authenticated.`) and exits 0; Yardlet takes
only the address from that line. Any other answer (signed out, offline, no answer in time, an `agy` without the action)
leaves the sign-in to whether the `gemini`/`antigravity` keychain item exists, which Yardlet checks without reading its
value. While signed in, Yardlet then reads `agy --version` and runs `agy usage --json` on 1.5.22 and later, or
`agy --print /usage --output-format json` on an earlier or unread version (`AntigravityUsage`); both print the same
answer. Choosing by version keeps a lookup to one run: a failed one (offline, signed out) is not tried again in the
other form. The CLI answers either command without a model turn and keeps no conversation for it (`num_turns` 0, an
empty `conversation_id`); like any `agy` run it writes its own log. Every run sets `AGY_CLI_DISABLE_AUTO_UPDATE`, so a
reading never starts `agy`'s own updater. The models share limits by group ("Gemini Models", "Claude and GPT models"), and
each group lists buckets with the share left (`remaining_fraction`) and when it refills (`reset_time`). A bucket marked
`"disabled": true` is not in force and gets no row: once a group's weekly limit is spent, the CLI sends its 5-hour
bucket that way with `remaining_fraction` 1 ("the 5-hour limit does not currently apply"). Each other bucket is
one row, named by its group without the word "models" and by its window's length ("Gemini · 7 day limit", "Gemini · 5
hour limit"), as Claude's and Codex's windows are named. The length comes
from the bucket's `window` (`weekly`, `daily`, or a count and a unit such as `5h`) or, when that is not one, from the
end of its `id`, which names the window too (`gemini-weekly`, `gemini-5h`); a bucket whose length neither gives keeps
the CLI's own name. An answer that is not `SUCCESS`, or none, shows no rows rather than 0. AI credits (`/credits`) are
not read. Each row keeps its group (`AccountUsageMetric.modelGroup`, which Codex's buckets fill too when an account has
several), and choosing an account counts a group's limits only for the models in it (`AccountRouting`): a task on
`claude-opus-5-5` has room while only the Gemini group is spent, and the reverse. A model is in a group when its name
holds the group's name or one of its families ("Claude", "GPT"). A task whose model is not known, or is in no group of the
reading, could be in any, so every group's limits count for it.

Every limit a person reads, on the Mac, Windows and the phone, says the share that is left (`UsageLimitRemaining`, one
rule for every app): "88% remaining", always with the word, "< 1% remaining" when something is left that rounds to 0,
and "0% remaining" when nothing is. Its bar is filled by what is left and empties as the window is used, in the
warning color at 20% remaining or less; a limit warning reads "Session limit has 10% remaining". The context ring
still fills as the conversation grows, money and credits are still amounts spent, and what agents read (the
`list_accounts` and account lines of the agent tools, a tool's refusal to start or message a task on a used-up plan,
and `usedPercent` in the remote protocol) keeps the share used; the notice above the composer and every error a person
sees about a used-up plan say it has 0% remaining.
Choosing an account still treats a window at or under 10% left as nearly spent.

Where an account's limits are summed up on one line (the menu bar's Usage lines, Settings › Harness Accounts, a task's
Usage card), each of these peer groups gives the one of its five-hour and weekly windows with the least left, named after
the group ("Gemini Weekly 64% remaining · Claude and GPT Weekly 0% remaining"), so a spent group is never left out; every row is
listed where all limits are (the account's limits popover, Settings › Usage). An account whose limits are not in groups
keeps "5h 72% remaining · Weekly 41% remaining", and so does a Codex account whose general limit sits beside a limit for one model
("GPT-5.3-Codex-Spark"): the general limit's windows sum it up, as in the Codex app.

Grok Build prints the plan's usage with `grok usage --json` (`GrokUsage`), which answers from Grok's background service
(the leader at `GROK_HOME/leader.sock`) and starts no model turn. Yardlet runs it only for a signed-in account and only
while that socket exists, so a reading never starts the service; Grok Build's own window or an earlier task starts it.
The answer comes only on what Grok calls its daemon route. On its shell route, which Grok 1.0.106 took here even with
a leader running, the CLI prints that it cannot show the plan's usage and exits 1; signed out it says so and exits 1; a team that meters its own turns gets `Usage limits are managed by your team.` and exit 0. None of
these, nor an answer that is not JSON, gives a row: the account keeps "not exposed" rather than 0. From the answer, the
object holding `creditUsagePercent` gives a "Monthly limit" row, refilled one month after `billingPeriodStart`, and
`onDemandUsed` over `onDemandCap` gives an "On-demand spending" row when the cap is above 0. Amounts are not shown,
since the CLI does not name their unit. The shell-route answer is the only one seen so far; the field names come
from the CLI's billing settings. Whether a Windows install offers that socket is not confirmed; without it, no rows.

## Before sending at a plan limit

Yardlet checks the latest account reading for the selected model before starting a turn or steering one.
An exact quota with no room left stops delivery (`AccountRouting.Headroom.isUsedUp`). A window stops counting
at its reset, including the instant of the reset. With several exhausted windows the last reset controls.
If a reset is missing the composer says so and a new reading can clear the limit. Estimates and missing
readings do not establish exhaustion. A provider can still reach a limit during a turn or between readings.

The Codex App Server can include `credits` in `account/rateLimits/read`. A positive balance, `hasCredits` or
`unlimited` changes the wording of the warning only. No balance is stored. The same check applies without
credit information, including to accounts with extra usage enabled. Banked resets have a separate confirmation.

Automatic assignment prefers eligible accounts with room. A schedule continuing a task can also move it
off an exhausted account while its cache lives, subject to the same history and move constraints.
When no eligible route remains, schedules, child tasks, subagents and automatic continuations report the
limit and its reset. A blocked follow-up stays in the queue with a failure reason for retry. A remote
send returns a refusal from the host. No automatic start, queue drain or remote command can authorize spending.
See [Account selection UX](ACCOUNT_SELECTION_UX.md) for the local composer's single-send confirmation.

## Continuing after a usage limit

A Claude Code task a plan limit stopped ends its turn on a limit card. Settings › Harness Accounts' **Continue automatically at
usage limit**, on unless turned off as Claude Code 2.1.291's own setting of that name is, arms the card's
"Auto-continue when limits reset" as the limit stops the turn, when the limit resets within a day. One that resets
later, such as a weekly limit days out, waits for the person to turn it on on its card, as Claude Code does not wait past
a day. Once the reset has passed the card offers Resume instead. Either sends the Claude app's own continue message under
the task's own account, and only while the task still stands at that card.

- An armed continue is saved and armed again after a relaunch, within a day of its reset. Claude Code drops its own wait
  when it relaunches.
- Turning the setting off disarms the continues it armed; a card the person armed keeps waiting. Nothing is left but
  the setting's value.
- While a continue waits for a reset still ahead, what another task (`send_message_to_task`), a schedule's run or CI
  auto-fix sends waits in the task's queue and goes right after the continue, as Claude Code holds what comes during
  its wait. The person's own message goes at once and takes over from the wait; if its turn hits the limit again, the
  card it ends on is armed in its place.
- A card read back from Claude's saved conversation takes its limit and reset from the CLI's words ("You've hit your
  session limit · resets 3:50am (Asia/Seoul)"): the saved records keep no limit report.

A Codex limit card names no reset time. On the latest card, **Continue with another account** switches
the task and asks Codex to continue only after the same thread has resumed on the chosen account.
There is no automatic continuation at reset for Codex.

An Antigravity CLI turn its plan limit stopped ends on a limit card too, with the CLI's words and the reset they name
(docs/NATIVE_SESSION_STORAGE.md, "Antigravity CLI conversations"). Yardlet never continues or moves an Antigravity task
on its own, so the setting arms nothing for it and its card offers no continue and no other account.

## Usage limit resets

A Codex account can hold banked resets of its plan limits. The App Server reports them in the
`account/rateLimits/read` answer Yardlet already reads for the limits (`rateLimitResetCredits`: `availableCount` and,
for each available reset, an opaque `id`, a `title` and `expiresAt`), so counting them takes no extra request.
Settings › Harness Accounts shows "N resets available" under the account's limits, the sidebar account menu and the menu bar
item add the count to the account's Usage line, and a Codex task's limit card offers "Use a reset (N left)" for the
account the task runs under. Each place opens the same confirmation: the limits a reset restores (the general `codex`
limit, not a model's own), the reset it takes (the one that expires first) and how many are left after it.

Only after the person confirms does Yardlet send `account/rateLimitResetCredit/consume` with an `idempotencyKey` and
that reset's `creditId` to that account's own App Server. The answers are `reset`; `nothingToReset`, when no limit is
close enough to its cap and nothing was used; `noCredit`; and `alreadyRedeemed`, an attempt sent again that had
already gone through, which reads as a reset. A use that got no answer keeps its key, and trying again sends the same
key, so one press never uses two resets. After an answer Yardlet checks the account again. No agent tool can use a
reset. For a personal ChatGPT plan the confirmation also links "Buy an instant reset…" to
`https://chatgpt.com/codex/purchase/reset`, the page the Codex app opens; Yardlet takes no payment.

Claude Code offers banked resets to some accounts behind a server-side flag, but only in its interactive
`/limit-reset` panel: no control request reads or uses them, and `get_usage` carries no count. Yardlet does not read
Claude's OAuth token to call the service itself, so Claude accounts show no resets. The same path takes them once
Claude Code reports them.

## Moving tasks to an account with room

**Settings › Harness Accounts → Move tasks to an account with room** (`AccountMovePreference`, on by default, shown once a
Claude Code account is saved besides the default login) lets Claude Code tasks leave an account that is nearly out of
its limit on their own. Only Claude Code tasks move, to the accounts Continue with another account offers them
(`TaskAccountSwitch`) that automatic assignment may use and that are signed in, and only when `AccountRouting.pick`
picks one with room that offers the task's model (`AppModel.accountWithRoom`); the provider session, scope and history
stay. A task on a model only its own plan offers therefore waits for its reset as one with no room elsewhere does.

What a move costs decides when one happens. Claude Code asks for a prompt cache that lives an hour after a
conversation's last request (`AccountRouting.promptCacheLifetime`), and caches are kept per account; only Claude
Code's own system prompt is cached across accounts. A task that moves while its cache lives makes the new account
process its whole conversation again at the cache-writing price, many times what an ordinary request costs; once the
cache has expired, the next request does that anyway, wherever the task is. So (`AccountRouting.move`):

1. An idle task on a nearly spent account whose cache has expired moves at no cost. A task without a runtime does
   not start its CLI for it (`AccountChange.automatic`).
2. A task a limit stopped moves and continues on the new account (the same message as Continue with another account,
   `UsageLimitContinuation.afterAccountSwitch`), unless the limit resets before its cache expires: then it stays, and
   its limit card is armed to continue at the reset, as "Continuing after a usage limit" above arms it (kept the same
   way, so it outlasts a relaunch). With no account with room it waits for the reset too, when the CLI named one. It
   waits only for a reset within a day, as Claude Code does; a continue the setting there already armed for that reset
   stays as it is, and only one the person armed keeps a task from moving.
3. A task whose cache lives stays on a nearly spent account until a limit stops it or its cache expires.

A task waiting for its reset that moves under rule 1 continues on the new account at once. Yardlet chooses no move
for a task in a turn or another change under way, such as its runtime starting (`AppModel.canMoveAutomatically`), and
checks the target's sign-in before it holds the task. A move never cuts into a turn: it goes through the path of an
account chosen during one (`TaskContinuationCoordinator.moveAutomatically`), so a task with background work or a
message on its way moves once that is over, with a line above the composer that says what the
move waits for ("Moving to <account> when its background work ends") and Cancel. The card a move continues from is
the one a stopped task continues from (`UsageLimitContinuation.card`). A turn that starts meanwhile cancels the move,
since it writes the cache again on the current account. Such a move never holds up the person, and never waits
forever (`AccountMoveHold`):

- A message the person sends meanwhile goes at once, on the current account, and calls the move off
  (`AppModel.send`). What another task, a schedule or auto-fix sent before waits in the queue and follows that turn,
  as what is queued during a limit's wait does ("Continuing after a usage limit" above).
- A move still waiting ten minutes after Yardlet chose it (`AccountMoveHold.yardletWaitLimit`) is given up, not
  forced: forcing it would end what still runs in the CLI, such as a dev server. The task stays where it is, and
  what was queued behind the move goes there
  (`ClaudeUsageLimitAppModelTests.testAMoveYardletChoseGivesWayToThePersonAndIsGivenUpAtItsDeadline`).

A move the person cancels, or one given up at its deadline, is not made again until the task works again.
A task that moved keeps why, in its hover card ("Switched from <account>: nearly out of its limit").

Nothing is read for this beyond what Yardlet holds: the accounts' readings, which a running task's own limit reports
keep current; an idle task's last activity (`SessionRecord.updatedAt`, never earlier than its last request but for an
idle compaction's, below); and, for a task a limit just stopped, the last answer, thinking or tool call before the
limit card in the conversation it holds (a compaction after it left nothing cached). Yardlet looks at one task when its
turn ends, at the tasks on nearly spent accounts when the set of Claude Code accounts with room changes (`ProviderConnectionStore.onReadingsChange`),
and once at the moment the next of those tasks' caches expires or a nearly spent limit resets; there is no periodic
scan.

While the setting is on, a schedule's run that continues a task whose cache lives stays on its account unless exhausted (see
[NATIVE_SESSION_STORAGE.md](NATIVE_SESSION_STORAGE.md), "Schedules and nearly spent accounts"). On or off, a run moves
its task first only when a move here would go at once (`AppModel.canMoveAutomatically` and `settlesForAccountMove`):
a task with background work, hosted runs or a message on its way stays, and the run goes on its account; a task already
waiting to move keeps that move, and the run's message goes after it; and one whose automatic move the person cancelled
stays until it works again. Turned off, Yardlet
looks at nothing, cancels the moves it was waiting to make, disarms the continues it armed, also before a relaunch, and
schedules move runs as they did before. Moving right after a compaction would also cost nothing, but a compaction happens inside a turn.
An idle compaction (next section) leaves the task's last activity as it was, so a task compacted while idle still
moves at the hour, once the compaction has ended.

Tests: `AccountRoutingTests.testATaskMovesOnlyWhenItsCacheIsLostAnywayOrALimitStoppedIt` (the rule),
`ClaudeUsageLimitAppModelTests.testALimitThatResetsAfterTheCacheExpiresMovesTheTaskToAnAccountWithRoom`,
`testALimitThatResetsBeforeTheCacheExpiresWaitsForTheReset` (with and without room elsewhere, and turning the setting
off), `testAnIdleTaskLeavesANearlySpentAccountOnceItsCacheHasExpired`,
`ScheduledTaskTests.testAContinuingRunMovesItsTaskOffANearlySpentAccountFirst`,
`ClaudeUsageLimitAppModelTests.testAScheduledRunLeavesATaskWhoseMoveWouldWaitOnItsAccount`, and the renders
`ClaudeProviderNoticeRenderingTests.testAnAutomaticMoveWaitsForTheResetOrSaysWhereTheTaskGoes`
(`.build/claude-provider-notices-qa/automatic-move-*.png`) and Settings › Harness Accounts in
`AccountListRenderingTests.testEachModeDrawsTheSameRows` (`.build/account-list-qa/manage-*.png`).

## Compacting idle Claude Code tasks

**Settings › General → Idle compaction** (`IdleCompactionPreference`, on by default, under Tasks) does for Claude Code
tasks what Claude Code's own `idleCompaction` setting does in its terminal and in the apps it recognizes: a long
conversation left idle is compacted shortly before its 1-hour prompt cache expires, so the next message does not write
the whole conversation to the cache again. Claude Code itself never does it in Yardlet's sessions: it compacts while
idle only in an interactive session or one an app on its list launched, and Yardlet runs it headless under its own
entrypoint, which it does not change. Nothing is written to Claude Code's settings.

The rules are Claude Code's (2.1.322; `IdleCompaction`). After a turn ends, the task's timer is armed from the last
request of the main conversation, as the CLI's stream reported it (`ClaudeAdapter`: the `message_start` usage, and its
`message_delta` output): only when that request used the 1-hour cache (it wrote 1-hour cache tokens, or wrote none and
the request before it did), and to fire nine tenths of the way to the cache's expiry, about 54 minutes after the
request. When it fires, Yardlet asks the CLI, without a turn, whether it compacts automatically at all
(`get_context_usage`'s `isAutoCompactEnabled`, which counts `autoCompactEnabled`, `DISABLE_COMPACT` and
`DISABLE_AUTO_COMPACT`) and for its effective settings (`get_settings`), and compacts only when every one of Claude
Code's conditions holds, else records which failed in the task coordination log (`idle-compaction`, with Claude Code's
own word for it):

- auto-compact is on (`compaction_off`) and `idleCompaction` is not false (`idle_compaction_off`): a person whose Claude
  Code settings turn either off gets no idle compaction, whatever Yardlet's switch says;
- the task was not set to another model since the request (`prefix_changed`), whose cache would not be the next
  request's;
- the last request used the 1-hour cache (`not_one_hour`), the cache is still warm and the timer is at most a minute
  late (`lapsed`), so a Mac that slept through it does not compact;
- the context, counted as the CLI counts it (input, cache writes, cache reads and output of the last response), is at
  least `max(100000, CLAUDE_CODE_IDLE_COMPACT_MIN_TOKENS ?? 200000)` tokens (`small`), the variable read from the CLI's
  effective settings or its environment;
- no request came after the one the timer was armed from (`newer_request`), and the plan limit the CLI last reported is
  `allowed`, not near or at the limit (`near_limit`).

Yardlet adds its own conditions on the task: its runtime is up, nothing in it works or waits (the same test a move to
another account makes: its turn, a question or approval, a message or shell output on its way, a shell command,
background commands or agents, `run_agent` runs, an edit, another change), and no move to another account is waiting
or under way. Anything sent to the task, or a turn it starts, cancels the timer; a turn's end arms it again. There is
one timer per task and no scan: what the timer needs comes from frames the adapter already reads.

The compaction is the composer's Compact session, `/compact`, sent without the person's part: it opens a turn of its
own with no request in the conversation (the turn before keeps its answer as its last word), the compaction marker
says it happened while idle, before the prompt cache expired, and how to turn it off (on remote clients too, as the
marker's `whileIdle`; [REMOTE_PROTOCOL.md](REMOTE_PROTOCOL.md)), and the command's printed output is left out. The
task runs while it compacts, so a message sent meanwhile waits for it as for any turn, and a move to another account
that comes due waits too. It does not mark the task unread, notify, move it up the list, or clear its
suggested next message, and a compaction's end arms no new timer: the CLI forgets its last request at a compaction.
A CLI that starts again, after a relaunch or for any other reason, arms nothing until the task's next turn, as Claude
Code arms only after a turn of its own process; so a task whose cache lapsed meanwhile is not compacted. Claude Code
saves the compaction as the `/compact` it was sent as, which its records cannot tell from one the person sent, so
Yardlet keeps the UUIDs of the latest 50 idle compactions with the task (`SessionRecord.idleCompactions`). The UUID
comes from the boundary on success and the command output on failure. On reopen, the marker shows
the idle note for a successful compaction or the provider's reason for a failure. See
[NATIVE_SESSION_STORAGE.md](NATIVE_SESSION_STORAGE.md).
Turned off, a timer that fires does nothing and none is armed; nothing else is kept.

Not the same as Claude Code: the request time is when its response began streaming rather than when the CLI sent it,
seconds later; Claude Code's cache renewals that Yardlet cannot see can only make Claude Code fire later, never earlier;
and Claude Code also skips while the person typed in its terminal within the last minute, which has no counterpart in
Yardlet's composer.

Tests: `ClaudeProviderStatusTests.testAnIdleTaskCompactsOnlyWhenClaudeCodeWouldBeforeItsCacheExpires` (the stream, the
CLI's answers and every rule), and the renders of the setting in `SettingsRenderingTests.testTheWholeListAndGeneralsHeadingsDraw`
(`.build/settings-qa/general-headings-*.png`) and of the marker in
`ClaudeProviderNoticeRenderingTests.testLimitCardsCompactionMarkersAndNoticeLinesRender`
(`.build/claude-provider-notices-qa/notices-*.png`).

## Account folder shape, finding sign-ins and removing accounts

Yardlet alone gives the multi-account experience Session Switch gives (continuing a conversation under another account,
automatic assignment), for people who do not use Session Switch. This section covers the shape of the account folders
it makes, how sign-ins in folders other than the default (`CODEX_HOME`, `CLAUDE_CONFIG_DIR`) are found, and how an
account is removed.

### Claude account folders: what stays per account and what is shared

A Claude folder that **Settings › Harness Accounts → Add another account → Continue to sign in** makes
(`~/.yardlet/connections/<UUID>/claude-code`) has the shape of a Session Switch account folder. Every entry of the
default folder (the config folder of Yardlet's default sign-in: `CLAUDE_CONFIG_DIR`, else `~/.claude`) that is not
per-account below becomes a link to it, and Claude Code makes the per-account entries inside the folder. The new
account's `projects` therefore resolves to the same real folder as the default sign-in's, and it takes part in a task's
account switch and in automatic assignment from the start. Code:
`Account/ClaudeAccountHome.swift`.

| Entry | Placement | Why |
|---|---|---|
| Every dot file (`.claude.json`, `.claude.json.backup`, `.credentials.json`, `.session_ingress_token`, `.last-cleanup`, ...) | Per account | The sign-in's identity (`oauthAccount`) and secrets. The macOS Keychain item is also named by a hash of the config folder's path (Session Switch 0.5.2 `keychainService`). |
| `backups` | Per account | Backups of that folder's `.claude.json`; sharing them could restore another account's config. |
| `policy-limits.json`, `remote-settings.json` and their signature, stamp and consent files (`policy-limits*`, `remote-settings*`) | Per account | Policy and remote settings the organization sends. |
| `mcp-needs-auth-cache.json`, `mcp-discovery-cache`, `hfi-auth.json`, and any other name containing auth, credential or token | Per account | MCP sign-in state and authentication files; MCP tokens live in the folder's own Keychain item. An unknown new entry with such a name is not shared either. |
| `cache` | Per account | `model-catalog`, `team-discovery.json` and `model-capabilities.json` differ by plan and organization. |
| `statsig`, `telemetry` | Per account | The account's feature flags and unsent events (`1p_failed_events.*`). |
| `projects` | Shared | The conversation history. Continuing under another account with the same session ID needs one real folder. |
| `sessions` | Shared | The registry of running Claude processes (`<pid>.json`). With one history, recognizing a conversation another account's process holds needs one registry too (`ClaudeConversationCatalog.runningSessionIDs`). |
| `plugins`, `skills` | Shared | What an account syncs from claude.ai is kept inside them in `synced/<organization UUID>_<account UUID>` buckets (the bucket name function in Claude Code 2.1.291; three buckets side by side in a maintainer's `~/.claude/plugins/synced`). Installed plugins and the user's own skills belong to the person. |
| `settings.json`, `settings.local.json`, `CLAUDE.md`, `agents`, `commands`, `hooks`, `rules`, `output-styles`, `workflows`, `keybindings.json` | Shared | The person's settings. Writing through a link keeps the link (a Session Switch folder's `settings.json` link stayed in place while the original changed). |
| `history.jsonl`, `file-history`, `shell-snapshots`, `session-env`, `plans`, `todos`, `tasks`, `teams`, `jobs`, `paste-cache`, `image-cache`, `usage-data`, `scheduled-tasks`, `ide`, `chrome`, `debug`, `downloads`, `local`, `state`, `stats-cache.json` and the rest | Shared | Records per session, project or machine. |

Evidence: the strings of the Claude Code 2.1.291 executable (the names under the config folder and their uses, the
`<org>_<account>` bucket name), Session Switch 0.5.2 (the JavaScript in its bundle and its executable's strings), and the
layout of five Session Switch folders on a maintainer's Mac read with `ls -la`. When Session Switch prepares an account
folder it links the default folder's entries the account folder lacks, so folders where the CLI ran before the links were
made keep real `plugins`, `skills`, `sessions` and `cache`, while folders made earlier link `cache` and `telemetry` too.
Session Switch's layout thus differs from folder to folder, so the table follows whether Claude Code ties each entry to
the account.

- **New folder:** the links are made before the sign-in. When the default folder has no `projects` yet, an empty one is
  made there (the folder Claude Code would make in the same place).
- **Afterwards:** a folder Yardlet made that shares its history with the default folder links what the default folder
  gained since each time the account is checked (as Session Switch prepares its folders before each launch). Only missing
  entries and empty folders change. A folder made before this change that keeps its own history changes only when the
  person chooses.
- **Sharing an existing folder:** when a saved Claude account keeps its history apart from the default sign-in, the
  account row's context menu has **Share With the Default Folder…**. Before anything changes, a sheet
  (`Views/AccountHomeShareSheet.swift`) shows the links to add, the empty folders that become links, what stays because
  it has content, and what stays because it links elsewhere. Only links are made; nothing is copied, moved or deleted. An
  empty folder is removed only with `rmdir`, so one that gained content meanwhile stays. When `projects` already holds
  conversations it stays, and the sheet only describes how to merge them (quit Claude Code everywhere, move the folders
  inside into the default folder's `projects`, then share again).

#### Links and deletion on Windows

Windows needs a permission for symbolic links that an ordinary account has only while Developer Mode is on, so
`FileLinks` (`Platform/Windows/WindowsFileLinks.swift`) links folders with junctions, which need none. A single file,
such as `settings.json` or `CLAUDE.md`, has no junction: it becomes a symbolic link where Windows allows one, and is
otherwise left out of the links (`ClaudeAccountHome.Plan.unlinkable`). The account then has its own file, the add dialog
and the sharing dialog say so, and in a folder Yardlet made a missing file is linked by the next account check once
Developer Mode is on. Signing out and deleting removes the links first, then moves the folder to the Recycle Bin
(`Platform/Windows/WindowsTrash.swift`).

### Finding sign-ins that are not saved

When Settings › Harness Accounts or either import sheet opens, Yardlet looks only in the places below
(`Account/AccountHomeDiscovery.swift`); it does not search the disk. Walking all of `~/Library/Application Support`
would reach protected folders such as Contacts and could raise permission prompts, so it is not done.

1. `CLAUDE_CONFIG_DIR` and `CODEX_HOME` in Yardlet's own environment.
2. Values written in shell files (`~/.zshenv`, `~/.zprofile`, `~/.zshrc`, `~/.zlogin`, `~/.bash_profile`, `~/.bashrc`,
   `~/.profile`, `~/.config/fish/config.fish`): `export VAR=…`, `VAR=… claude` (inside an alias too) and fish's
   `set -gx VAR …`. A value with a variable other than `~` or `$HOME`, a relative path and a commented line are left out.
   The files are only read.
3. `~/.claude` and `~/.codex`, which the Claude and Codex apps use, when the default sign-in is elsewhere.
4. Folders in the home folder named `~/.claude-…`, `~/.claude_…`, `~/.codex-…` or `~/.codex_…` (a common naming for
   accounts split by shell aliases).
5. Session Switch account folders (`~/Library/Application Support/Session Switch/accounts/*`).
6. Folders of the same shape beside a saved Claude or Codex account's folder. Multi-account tools keep their account
   folders side by side, so adding one of a tool's folders shows the others. Folders directly in the home folder are not
   looked beside.

The default folders and saved account folders (the same real folder through links) are left out. A folder found by its
place alone (4 and 6) must hold a sign-in file (Claude `.claude.json`, Codex `auth.json`); a folder a setting names (1
and 2) may hold only history (`projects`, `sessions`). For Claude only the address and organization in `.claude.json`'s
`oauthAccount` are read; for Codex only whether files exist is checked (the contents of `auth.json` are not read). The
folders appear under the account list as **Accounts You Can Add**, with where each was found, and **Add** saves the folder
as it is. For a Claude folder whose history is apart or whose links are missing, the sheet above first shows what would
change and offers **Add As It Is** and **Link and Add**. **Choose existing account folder…**, where the person picks a
folder, stays.

A multi-account tool Yardlet does not know by name is handled by the general rules 4 and 6: once one of its folders is
saved as an account, the others appear under Accounts You Can Add.

### The organization on an account row

Account rows and account block headers put the organization after the address ("owner@example.com · Personal",
"owner@example.com · Example Team"). claude.ai's default name for a personal organization, "<address>'s Organization",
reads as "Personal" (`AccountIdentityProjection.organizationTitle`). In a narrow row the organization keeps its room and
the address shortens in the middle. The plan line no longer repeats the organization ("Claude Team plan · Example Team"
→ "Claude Team plan"). The sidebar account menu's "address (organization)" is unchanged.

The address and its organization come before the limits beside them (`AccountRowColumns`): the limits keep the width
they need while that leaves the address its whole width, and otherwise a limit name longer than six ems, such as
Antigravity CLI's "Claude and GPT · 7 day limit", shortens to as little as four and a half
(`AccountLimitWindowList.nameShortening`). A window's own name ("5 hour limit", "Weekly limit") is never cut, so a Claude
Code or Codex row is drawn as before. The limits popover keeps the full names.

### Removing an account

Each account row in Settings › Harness Accounts has a menu, opened with a right click or with the "…" button under the row's
limits or status (under them, so it takes no width from the account's name). A saved account's menu has two removal
items. The default sign-in (`~/.claude`, `~/.codex`)
is not removed; its row signs it out instead ("Signing the default sign-in out" below). That sign-out applies only to
the default sign-in (`AccountCenterModel.logout` runs with a broker that has no connection) and never reaches a saved
account's folder.

- **Remove from List…:** clears only Yardlet's record of the connection, its last reading, the new-task account choice
  and its automatic-assignment answer (`ProviderConnectionStore.remove`). The sign-in and folder stay. Tasks on that
  account keep their own copy of the binding (`SessionRecord.connection`), so they go on in the same folder with the same
  scope. The confirmation is short: "The login and its folder stay. The N tasks on this account go on in that folder as
  before." N counts archived tasks too, since they keep the binding as well. This is the only removal for a Session
  Switch folder.
- **Moving the tasks first:** For a saved Claude account, when the signed-in default login
  (`TaskAccountSwitch.defaultClaudeCode`, shown by its address) or another saved, signed-in Claude account shares the
  source's `projects` directory, **Remove from List** offers to move all tasks there or leave them in the current
  folder. For a saved Codex account
  the destinations are the signed-in default login (`TaskAccountSwitch.defaultCodex`, shown by its address) and other
  saved, signed-in Codex accounts with a different home; each task's conversation is copied there
  ([NATIVE_SESSION_STORAGE.md](NATIVE_SESSION_STORAGE.md), "Codex account switch"). Folders signed in to the
  same address and organization appear first, followed by other eligible accounts in list order. A signed-out
  account, one awaiting subscription payment, an account whose own tasks are moving, and a folder with separate
  history are ineligible.
  **Move and Remove** checks the destination's own CLI: Claude Code with `auth status`, whose address and organization
  must match the selected destination, and Codex with a fresh account reading (`account/read`), which must be signed
  in and current. A changed login stops the move. A continue armed for the source's quota reset follows
  the task only between folders of the same account.
  Then each task changes as **Choose account** changes one: the binding alone changes, and the provider session ID,
  scope and history stay. Archived tasks move too and stay archived. A listed task that had a runtime gets it back under
  the target's login with the same session ID; one without starts there at its next turn. A task waits while the memory
  saver would keep its runtime, except for being on screen and for session jobs, which the resumed runtime brings back:
  a turn or a question, messages or a shell command on their way, the harness's background commands (closing the
  runtime would end them), subagents it hosts, an edit, its runtime starting, or another change or continuation. It
  moves once that is over: what ends it wakes the move (`AppModel.taskMayHaveSettled`), at once for the end of a turn,
  a change or a shell command, and within a second for a change in its conversation or queue; a move nothing wakes
  looks again every ten seconds (`TaskWaits`). The account's row shows how many still wait. From
  the target's confirmation on, nothing new starts on the account: automatic assignment and the account lists that
  start or move a task leave it out, the new-task account choice and the schedules that named it move to the target,
  and a task started on it any other way (an agent naming it, a schedule made meanwhile) starts on the target
  (`ProviderConnectionStore.startConnection`). Only when every task has moved does the account leave the list. A task
  that cannot move stays on the account, and the account then stays on the list with the reason on its row and takes
  new tasks again; choosing Remove from List again moves the rest. A confirmed move is kept in Yardlet's preferences
  (`Yardlet.accountTaskMoves`, account → target, `native:<harness>` for a default login) until it ends, so after
  a quit the next launch goes on with it (`AppModel.continueAccountTaskMoves`) and asks the target's CLI again. A move
  to a default login stores a null binding on each task, points the schedules at `native:<harness>` and sets the
  new-task account back to the default. For Claude Code nothing in either folder is copied, moved or deleted; for Codex
  only each task's rollout is copied, and the source home keeps its copy.
- **Sign Out and Delete…:** offered only for a Claude, Codex or Grok Build folder Yardlet made
  (`<connections>/<UUID>/<harness>`, `signOutAndDelete`), the CLIs that sign out from the command line without asking.
  Yardlet runs that CLI's `auth logout` (Codex and Grok Build: `logout`) in the folder's environment; only when it
  succeeds does it take the account off the list, remove every link in the folder first (only `unlink`), and move the
  `<UUID>` folder to the Trash. When the sign-out fails, nothing changes. When tasks use the folder, the confirmation
  offers only Remove from List. The shared originals (`~/.claude` and the like) and Session Switch folders have no way to
  be deleted from Yardlet.

### Signing the default sign-in out

While the default sign-in's last reading says its CLI can sign out, its row's menu in Settings › Harness Accounts offers what
the Harnesses page offers beside it (`AccountListProjection.defaultLoginActions`): **Sign Out…** (**Disconnect
Provider…** for OpenCode and Pi, which connect model providers, where connecting another needs no sign-out) and, for an
account sign-in, **Sign In With Another Account…**. A harness that keeps its sign-in in one place and cannot have a
separate account folder (the keychain items of Antigravity CLI and Cursor Agent,
`HarnessConnectionCapabilities.supportsSeparateHome`) changes account only this way.

- Both confirm first, then run the harness's own sign-out command in the sign-in console
  (`HarnessAccountBroker.logoutCommand`), as the Harnesses page does.
- A sign-out that exits (`claude auth logout`, `codex logout`) is finished when it exits with 0. One the CLI does in
  its own terminal and stays open after (`/logout` in Antigravity CLI, Kimi Code and Pi) is finished when the harness's
  credential-free probe reads the default sign-in signed out; the console then stops the CLI, and that reading becomes
  the sign-in's reading.
- Sign In With Another Account then starts the harness's sign-in in a new terminal of the same console. A sign-out that
  fails or is cancelled starts nothing. Grok Build offers sign-out only for a stored login. A login supplied solely by
  the environment remains available while the environment supplies it.
- No file, folder, task binding or saved account changes.

The Antigravity CLI row shows the signed-in address that `AGY_CLI_CDE_AUTH_ACTION=check agy` prints
(`Already authenticated as <email>.`); when `agy` prints only `Already authenticated.` or the check falls back to
keychain item presence, the row says "Unknown account". Yardlet never reads the keychain item's value.

### Importing conversations from other folders

- Both import sheets (conversations from other apps, and per folder) list found folders in the account choice, marked
  "(folder found)". Importing a conversation under one saves the folder as an account first
  (`ProviderConnectionStore.saveIfFound`). History is not moved or copied.
- "Import Conversations from Other Apps" chooses a Codex account too, not only the default Codex sign-in's threads.
- In the same sheet the Claude list adds, after the Claude app's open sessions, the 200 most recent other conversations in
  the chosen account folder's `projects` (`ClaudeConversationCatalog.recentConversations`), so
  conversations held in that folder through a terminal or another tool appear too. Each conversation's folder is the `cwd` its transcript records.

### Switching a Codex thread

Yardlet checks the destination through its Codex App Server (`account/read`). A signed-out, unverified,
duplicate or payment-blocked login cannot take the task. Once idle, the task releases its writer and
detaches. Yardlet transfers only the saved rollout, changes the binding and asks the destination App Server
to `thread/resume` by ID with the usual working directory, additional roots, permissions and paged history.
If the server rejects the paging fields, the retry keeps the same workspace and permissions.
The original thread ID and Yardlet task stay the same. The default login is a
destination too. [Native session storage](NATIVE_SESSION_STORAGE.md) describes the files and return trip.

A shared task App Server runs with `thread_unload_delay_secs=0`. The default grace period can leave a
writer alive for a minute after `thread/unsubscribe`. Yardlet checks the writer lock before copying,
without stopping a server that still has other tasks.

The two homes keep separate databases, writer locks, configuration and sign-ins. Yardlet uses no proxy,
credential transfer, direct database updates, history injection or unstable path override. The rollout
includes the conversation, tool results and any encrypted items. A switch makes this history available
to the chosen account. Switching back replaces its earlier copy with the active account's version.
The copies are independent between switches. Continuing the inactive copy outside Yardlet can create
changes that the next switch back will overwrite.

With Codex 0.177.1 a reasoning turn and a follow-up under another ChatGPT login succeeded with the original
encrypted reasoning intact. This checks one pair of accounts. OpenAI has rejected encrypted content across
organizations with `invalid_encrypted_content` ([Codex issue 13724](https://github.com/openai/codex/issues/13724)).
A successful local resume cannot guarantee acceptance of the next model request. Yardlet leaves the
encrypted content intact and shows provider errors.

### Verification

`AccountHomeTests` (the new folder shape, sharing an existing folder, the finding rules, importing another folder's
conversations, Remove from List and Sign Out and Delete; a fake that removes instead of using the Trash, and a fake CLI
for the sign-out), `AccountIdentityTests` (the organization), and
`AccountListRenderingTests.testSettingsNamesOrganizationsAndOffersFoldersFound` (Settings › Harness Accounts and the sheet, light
and dark, `.build/account-list-qa/manage-found-*` and `share-sheet-*`). The confirmations are AppKit alerts that a
windowless render cannot draw, so only their text is given above.

Choosing an account during a turn: `ClaudeAccountFolderTests.testSwitchResumesTheSameSessionOnlyUnderASignedInSharedAccount`
(nothing restarts during the turn or while it waits for approval, a cancelled choice leaves the task, the switch at the
turn's end resumes the same session and the message sent meanwhile goes to the new account's runtime, and a refused
switch shows its reason and pauses that message) and `ComposerStreamQARenderingTests` (the line and the composer's
Return, light and dark, `.build/composer-stream-qa/composer-claude-moving-account-*`; both wordings of the line under
a limit warning, `.build/claude-provider-notices-qa/notices-*`).

Signing the default sign-in out: `AccountListTests.testSettingsListsEveryFilteredHarnessGroupedByAccountAndSearchable`
(which rows offer which items) and `AccountListRenderingTests.testTheDefaultLoginSignsOutOrInWithAnotherAccountFromItsRow`
(the row's menu as a right click builds it, and its "…" button; a fake `agy` that stays open after `/logout` with a
fake probe, signing out alone and then signing in with another account; a fake `claude` whose `auth logout` exits;
light and dark, `.build/account-list-qa/default-login-*`).

Moving the tasks first: `ClaudeAccountFolderTests.testMovingAnAccountsTasksKeepsTheirSessionsAndRemovesItOnceAllMoved`
(fake account folders and CLI: which folders qualify, a target whose CLI reports another address takes nothing, not even
new tasks, a task in a turn moves when its turn ends without waiting for the next look, the archived task stays archived
with the new binding saved, only the task that had a runtime resumes, and once the target is confirmed automatic
assignment leaves the account out while the new-task choice, a schedule, an agent naming the account and a task started
on it go to the target), `ClaudeAccountFolderTests.testAMoveAQuitCutOffGoesOnAtTheNextLaunch` (a move cancelled
mid-wait is kept, the relaunched store keeps the account out of new tasks, the move finishes and leaves no preference
behind) and
`AccountListRenderingTests.testRemovingAnAccountOffersToMoveItsTasks` (the sheet and the waiting row, light and dark,
`.build/account-list-qa/move-sheet-*` and `move-waiting-*`). For Codex, `CodexAccountSwitchTests.testRemovingASavedLoginMovesEveryTaskToTheDefaultLoginWithItsConversation`
(idle, working, provider-archived and threadless tasks move to the default login with their rollouts, the schedule
names `native:codex`), `testAFailedCopyKeepsTheAccountAndAnotherSavedLoginTakesTheTasksOnceItCan` (a signed-out
destination is not offered, a missing rollout keeps that task and the account, the retry finishes on another saved
login), `testAMoveToTheDefaultLoginCutOffByAQuitGoesOnAtTheNextLaunch` and
`testCodexRemovalSheetNamesTheDefaultLoginAndCopiesConversations` (`.build/codex-account-qa/removal-*`). With the Claude Code 2.1.308 CLI and two empty account
folders linking `projects` to one folder, starting the CLI as Yardlet resumes a task (`--resume=<id>`, stream JSON, only
the `initialize` request) found the saved conversation through either folder and answered; an unknown ID ended with "No
conversation found". No sign-in or model turn was involved.

## Skill and plugin switches

A task's harness settings sheet lists the skills and plugins its harness reports. Where the harness turns one on and
off with its own command, the row has a switch, and Yardlet changes nothing else:

- **Codex:** every skill, through the App Server's `skills/config/write` with the skill file's path. Codex writes a
  `[[skills.config]]` entry with `enabled = false` to `config.toml` in the account's home and drops it when the skill is
  turned on again. Codex plugins are installed and removed in Codex and have no switch.
- **Claude Code:** every plugin the account installed, on or off, from `claude plugin list --json` (the entries with
  `scope: user`), through `claude plugin enable|disable --scope user --json`, run with the account's
  `CLAUDE_CONFIG_DIR` as its sessions are (`ClaudeAccountPlugins`). The value is `enabledPlugins` in the config folder's
  `settings.json`, the scope the Claude app's Manage plugins changes. Plugins installed for a project (`project` and
  `local` scope) belong to that repository's `.claude/` files and are not listed. Skills outside plugins have no command
  that turns them off and are not listed. Listing and switching start no session and no model turn.

**Where the sheet opens.** With a task open, for any harness:

- **⌘K:** "Harness settings…" among the task's commands, at the sheet's first section. On Windows it is in the task's
  title menu.
- **Codex's Skills list in the composer:** "Manage skills…" under a divider at its bottom, at Skills.
- **Claude Code's `/plugin` (or `/plugins`) in the composer,** chosen from the typed `/` list or sent: the draft is
  cleared and the sheet opens at Plugins, where the account's plugins are listed and switched. Claude Code manages
  plugins with `/plugin` in its terminal only: 2.1.327 neither lists it in a stream-JSON session's commands nor runs
  it there, and answers "/plugin isn't available in this environment" without a model turn. The composer adds the row
  only while the CLI lists no command of either name, so a CLI that lists its own `/plugin` gets it
  (`ClaudeComposerCommands.pluginManager(given:)`).
- **An error card in the conversation,** from its "Harness settings" button where the card offers one.

Yardlet keeps none of these values. The sheet reads them from the harness each time it opens, so a change made in the
harness's own app or CLI shows there, and removing Yardlet leaves what the same change in the harness's own app would.
A switch shows what the harness last reported: a refused change leaves it where it was, and the harness's reason shows
under the sheet's sections. A plugin already as asked (`alreadyInGoalState`) counts as done.

**Whose tasks a switch reaches.** The change goes into the account's settings file. An account folder Yardlet made
reads the default folder's `settings.json` (Claude Code) or `config.toml` (Codex) through a link ("Claude account
folders: what stays per account and what is shared" above), and both CLIs write through the link and keep it (Claude
Code 2.1.327 and Codex 0.169.0, in temporary folders). A switch there reaches the default sign-in, every other account
linked to the same file, and the harness's own app and terminal where they use the default folder. The line above the
switches says which applies, "all tasks on this account" or "all tasks on the accounts that share these settings",
from the file each known account folder (the default and the saved accounts) resolves to (`HarnessSwitchReach`).

**When a change takes effect.** Both CLIs keep a running session's skills and plugins as it started with them, so the
line says the change applies starting with new tasks. Both were checked with the App Server or the stream-JSON CLI in a
temporary home, their model requests going to a local server that refused them:

- Codex 0.169.0 sends the skill list once, in a developer message at the start of a thread, and keeps it in the
  thread's history. After `skills/config/write`, the next turn of the same thread still carried the old list; the first
  turn of a new thread did not have the skill.
- Claude Code 2.1.327 loads plugins when it starts. After `claude plugin disable`, the running session still announced
  the plugin's skill at its next turn. Its `reload_plugins` control request removes the plugin from the session's
  commands, but the skill list the model was already sent stays in the conversation, and a reload that changes the
  session's tools rewrites its prompt cache. Yardlet does not send it, so a Claude Code task picks up a change when its
  CLI next starts.

Verification: `HarnessSettingsSheetTests` (which rows have switches and the line above them),
`HarnessSettingsSwitchTests.testClaudeCodePluginSwitchesGoThroughTheHarnessAndFailClosed` (listing without starting the
task, a switch the harness applies, one it refuses, and the line for a linked and an unlinked `settings.json`),
`ClaudeAdapterTests.testAccountPluginsAreTheAccountsOwnInstallsAndASwitchReadsTheCLIsResult` (what is read from the
CLI's output), `ComposerSessionOptionsProjectionTests.testCommandListsComeFromEachProvidersOwnSource` (the `/plugin`
row and when it gives way to the CLI's own), `HarnessSettingsSheetRenderingTests`
(`.build/harness-settings-qa/<language>-claude-code-plugins-*`, `-codex-skills-*`, `-palette-*` and
`-skills-popover-*`, light and dark), and the opt-in live checks
`ClaudeAdapterLiveTests.testLiveAccountPluginSwitchesInATemporaryConfigFolder` and
`CodexAdapterLiveTests.testLiveSkillSwitchInATemporaryHome`, which run the real CLIs in temporary folders.

