# Features

A one-page tree of what Yardlet does today. It is a pointer tree only: each line names a capability and links to
the document section (or, where no document covers it, the source file) that owns its behavior, and the details
stay there. When a capability ships, add a one-line pointer under the area it belongs to; when one is removed,
remove its line. Each capability appears once, under the area that owns it.

## Harnesses and accounts

- **Supported harnesses**: Codex, Claude Code, OpenCode, Antigravity CLI, Kimi Code, Grok Build, Kiro CLI, Cursor
  Agent, Muse Code, Pi and Hermes Agent, each through its own transport ([ARCHITECTURE](ARCHITECTURE.md#harness-adapters))
  - Coding harness versus resident personal agent role ([ARCHITECTURE](ARCHITECTURE.md#harness-adapters))
  - Yardlet Harness Protocol between adapters and the app ([YARDLET_HARNESS_PROTOCOL_V1](YARDLET_HARNESS_PROTOCOL_V1.md))
  - What each harness supports: model path, extra accounts, limits, account moves ([PROVIDER_CONNECTIONS](PROVIDER_CONNECTIONS.md#support-boundaries))
- **Installing and updating CLIs**
  - Install a missing harness CLI from Settings ([PROVIDER_CONNECTIONS](PROVIDER_CONNECTIONS.md#installing-a-harness-cli))
  - Finding the CLI the Claude app ships and relocating a moved runtime ([NATIVE_SESSION_STORAGE](NATIVE_SESSION_STORAGE.md#runtime-paths))
  - Settings › CLI Updates and automatic CLI updates ([code](../Sources/NativeHarnessClient/Runtime/CLIUpdateCenter.swift))
  - Per-task harness settings, skill and plugin switches ([PROVIDER_CONNECTIONS](PROVIDER_CONNECTIONS.md#skill-and-plugin-switches))
- **Accounts**
  - Add, find, organize and remove accounts in Settings › Harness Accounts ([PROVIDER_CONNECTIONS](PROVIDER_CONNECTIONS.md#what-the-user-does))
  - Account choice flows and the Choose account menu ([ACCOUNT_SELECTION_UX](ACCOUNT_SELECTION_UX.md))
  - Which CLIs keep a second account, and duplicate sign-ins ([PROVIDER_CONNECTIONS](PROVIDER_CONNECTIONS.md#which-clis-can-keep-a-second-account), [duplicates](PROVIDER_CONNECTIONS.md#duplicate-sign-ins))
  - Signing in when only the Claude app holds the login ([PROVIDER_CONNECTIONS](PROVIDER_CONNECTIONS.md#signing-in-when-a-login-is-missing))
  - Account folder shape, discovery, removal and sign-out ([PROVIDER_CONNECTIONS](PROVIDER_CONNECTIONS.md#account-folder-shape-finding-sign-ins-and-removing-accounts))
- **Plan limits and automatic routing**
  - Claude, Antigravity and Grok Build (`grok usage --json`) plan limit lookup ([Claude](PROVIDER_CONNECTIONS.md#claude-plan-limit-lookup), [Antigravity and Grok Build](PROVIDER_CONNECTIONS.md#antigravity-account-and-plan-limit-lookup))
  - Automatic account for new tasks ([PROVIDER_CONNECTIONS](PROVIDER_CONNECTIONS.md#what-the-user-does))
  - Continue automatically at a usage limit ([PROVIDER_CONNECTIONS](PROVIDER_CONNECTIONS.md#continuing-after-a-usage-limit))
  - Codex banked limit resets ([PROVIDER_CONNECTIONS](PROVIDER_CONNECTIONS.md#usage-limit-resets))
  - Move tasks to an account with room ([PROVIDER_CONNECTIONS](PROVIDER_CONNECTIONS.md#moving-tasks-to-an-account-with-room))
  - Daily evaluation that suggests harnesses and models per kind of work ([code](../Sources/NativeHarnessClient/Domain/RoutingEvaluation.swift))
- **Token usage**: counts by day, model, project and task, API-equivalent cost and pace ([TOKEN_USAGE](TOKEN_USAGE.md))

## Tasks and sessions

- **Session storage**: provider ID, storage scope and account kept together ([NATIVE_SESSION_STORAGE](NATIVE_SESSION_STORAGE.md#task-identity-and-storage-scope))
  - Yardlet's own index, drafts and read caches ([NATIVE_SESSION_STORAGE](NATIVE_SESSION_STORAGE.md#yardlets-own-records))
  - What stays with the provider ([NATIVE_SESSION_STORAGE](NATIVE_SESSION_STORAGE.md#what-stays-with-the-provider))
- **Opening and following sessions**
  - Opening saved tasks and reading long histories in parts ([open](NATIVE_SESSION_STORAGE.md#opening-a-saved-task), [parts](NATIVE_SESSION_STORAGE.md#reading-long-histories-in-parts))
  - Following the Codex and Claude Code session lists without import ([NATIVE_SESSION_STORAGE](NATIVE_SESSION_STORAGE.md#following-the-session-list))
  - Importing conversations from other apps and folders ([apps](NATIVE_SESSION_STORAGE.md#importing-conversations-from-other-apps), [folders](PROVIDER_CONNECTIONS.md#importing-conversations-from-other-folders))
  - Antigravity CLI conversations ([NATIVE_SESSION_STORAGE](NATIVE_SESSION_STORAGE.md#antigravity-cli-conversations))
  - Provider titles ([NATIVE_SESSION_STORAGE](NATIVE_SESSION_STORAGE.md#provider-titles))
- **Changing a conversation**
  - Edit the latest message, fork, and restore files ([NATIVE_SESSION_STORAGE](NATIVE_SESSION_STORAGE.md#editing-forking-and-restoring-files))
  - Side chat beside a task ([code](../Sources/NativeHarnessClient/Views/SideChatPanel.swift))
  - Subagent conversations in the subtask pane ([NATIVE_SESSION_STORAGE](NATIVE_SESSION_STORAGE.md#reading-subagent-conversations))
- **Organizing tasks**
  - Archive and unarchive ([NATIVE_SESSION_STORAGE](NATIVE_SESSION_STORAGE.md#archive-and-unarchive))
  - Move a task to another project or to Chats ([NATIVE_SESSION_STORAGE](NATIVE_SESSION_STORAGE.md#moving-a-task-to-another-project))
  - Child tasks nested under their parent ([NATIVE_SESSION_STORAGE](NATIVE_SESSION_STORAGE.md#a-tasks-parent-link))
  - Tasks that touched a file ([NATIVE_SESSION_STORAGE](NATIVE_SESSION_STORAGE.md#index-of-tasks-that-touched-a-file))
  - Recreate a missing task folder or worktree ([NATIVE_SESSION_STORAGE](NATIVE_SESSION_STORAGE.md#continuing-after-a-task-folder-is-removed))
  - Git worktrees for new tasks ([code](../Sources/NativeHarnessClient/Diff/TaskWorktreeService.swift))
- **Running tasks**
  - Messages sent while a task works: send now (steer) or queue after the turn ([code](../Sources/NativeHarnessClient/Runtime/FollowUpQueue.swift))
  - Send now in Antigravity tasks, off by default ([README](../README.md#off-by-default))
  - Per-task Codex mode, Claude context limit and next message suggestions ([NATIVE_SESSION_STORAGE](NATIVE_SESSION_STORAGE.md#yardlets-own-records))
  - Idle compaction of Claude Code tasks ([PROVIDER_CONNECTIONS](PROVIDER_CONNECTIONS.md#compacting-idle-claude-code-tasks))
  - Memory saver: idle task runtimes are released and come back on return ([code](../Sources/NativeHarnessClient/Domain/HarnessMemorySaver.swift))
  - Continue running work after Yardlet quits or updates ([code](../Sources/NativeHarnessClient/Domain/RestartResume.swift))
  - Last context usage and its history ([NATIVE_SESSION_STORAGE](NATIVE_SESSION_STORAGE.md#reading-the-last-context-usage-and-its-history))
  - Task resource usage window ([NATIVE_SESSION_STORAGE](NATIVE_SESSION_STORAGE.md#reading-task-resource-usage))

## Window, conversation and review

- **Window and home**
  - Home with Now (desk) and Projects views ([code](../Sources/NativeHarnessClient/Views/AppShell/DeskHome.swift))
  - Window tabs and split view ([code](../Sources/NativeHarnessClient/Views/AppShell/SplitLayoutView.swift))
  - Command palette and task search ([code](../Sources/NativeHarnessClient/Views/AppShell/CommandPalette.swift))
  - Session rail: context, changes and agents cards ([code](../Sources/NativeHarnessClient/Views/SessionRail/SessionRailView.swift))
  - Find in conversation ([code](../Sources/NativeHarnessClient/Views/ConversationFindBar.swift))
  - Approval cards, question forms, plan review and MCP elicitation forms in coding tasks ([cards](../Sources/NativeHarnessClient/Views/Conversation/Cards/ConversationRequestCard.swift), [elicitation](../Sources/NativeHarnessClient/Views/Conversation/Cards/CodexMCPElicitationFormView.swift))
- **Composer**
  - Model, effort, mode and provider options; slash commands; file mentions ([code](../Sources/NativeHarnessClient/Views/Composer/PromptComposer.swift))
  - Images and files as input, with image markup ([code](../Sources/NativeHarnessClient/Views/Composer/ImageMarkupEditor.swift)); audio, video and PDF attachments for ACP harnesses that accept them ([policy](../Sources/NativeHarnessClient/Domain/HarnessComposerInputPolicy.swift), [ACP media](NATIVE_SESSION_STORAGE.md#antigravity-cli-conversations))
  - Background tasks bar ([code](../Sources/NativeHarnessClient/Views/Composer/BackgroundTasksBar.swift))
- **Conversation media**: pictures, videos and sounds, Mermaid diagrams, Codex visualizations and the same view for other harnesses ([CONVERSATION_MEDIA](CONVERSATION_MEDIA.md))
- **Review**
  - Diffs of the last turn, comments on diff lines, and Markdown review ([code](../Sources/NativeHarnessClient/Views/DiffPane.swift))
  - Pull request tab with checks through `gh`, and pull request links from history ([README](../README.md#what-it-does), [links](NATIVE_SESSION_STORAGE.md#reading-pull-request-links))
  - Offer to send failing CI checks to the task ([code](../Sources/NativeHarnessClient/Presentation/PullRequestAutoFix.swift))
  - Codex review targets ([code](../Sources/NativeHarnessClient/Views/CodexReviewTargetSheet.swift))
- **Files and terminal**
  - Files pane with auto-save, three-way merge conflict resolution, live Markdown editing, external editors and media previews ([FILES](FILES.md))
  - Task terminal tabs, below or beside the conversation ([code](../Sources/NativeHarnessClient/Views/TerminalPane.swift))
  - Local servers a task starts, shown beside its title ([code](../Sources/NativeHarnessClient/Runtime/TaskServers.swift))

## Personal agents

- **Providers**: ChatGPT dots and Hermes Agent profiles in the sidebar, in tabs and split panes ([PERSONAL_AGENTS](PERSONAL_AGENTS.md#providers))
  - Hermes Agent through its gateway ([PERSONAL_AGENTS](PERSONAL_AGENTS.md#hermes-agent))
  - Provider boundary ([PERSONAL_AGENTS](PERSONAL_AGENTS.md#provider-boundary))
- **Conversation**
  - Messenger-style reading, replies, drafts, files and photos ([reading](PERSONAL_AGENTS.md#reading), [sending](PERSONAL_AGENTS.md#sending-and-drafts), [files](PERSONAL_AGENTS.md#files-and-photos), [replies](PERSONAL_AGENTS.md#replies))
  - Opening the dot where its provider shows it ([PERSONAL_AGENTS](PERSONAL_AGENTS.md#opening-the-dot-where-the-provider-shows-it))
  - What the dot is doing ([PERSONAL_AGENTS](PERSONAL_AGENTS.md#what-the-dot-is-doing))
- **Details**: dot details, outputs and Activity tasks ([details](PERSONAL_AGENTS.md#dot-details), [outputs](PERSONAL_AGENTS.md#outputs), [Activity](PERSONAL_AGENTS.md#reading-an-activity-task))
  - Hermes memory editor for `SOUL.md`, `USER.md` and `MEMORY.md` ([PERSONAL_AGENTS](PERSONAL_AGENTS.md#hermes-agent))
- **Watching**: new messages while elsewhere, and kept readings ([new](PERSONAL_AGENTS.md#new-messages-while-you-are-elsewhere), [kept](PERSONAL_AGENTS.md#kept-readings))
- **Requests and questions**: approval and input cards ([PERSONAL_AGENTS](PERSONAL_AGENTS.md#requests-and-questions))
  - Shared safety rules: sensitive writes once, re-approval on changed terms, 30-minute lapse, secure forms, browser handoff ([PERSONAL_AGENTS](PERSONAL_AGENTS.md#safety-rules-every-providers-cards-share))

## Built-in browser and vault

- **Browser host**: windowless Chromium (CEF) panel with up to 9 tabs per task ([BROWSER_HOST](BROWSER_HOST.md#1-overview))
  - Tabs, waiting prompts, downloads, developer tools, memory saver, autofill offers ([BROWSER_HOST](BROWSER_HOST.md#3-decisions))
  - Input, IME and trackpad ([BROWSER_HOST](BROWSER_HOST.md#4-input))
  - VoiceOver ([BROWSER_HOST](BROWSER_HOST.md#5-accessibility-voiceover))
  - Sound indicators and muting tabs the agent uses ([BROWSER_HOST](BROWSER_HOST.md#3-decisions))
  - Known limits, such as iCloud Keychain passkeys ([BROWSER_HOST](BROWSER_HOST.md#10-known-limits))
- **Profiles**: shared, named and temporary profiles ([BROWSER_SESSION_ISOLATION](BROWSER_SESSION_ISOLATION.md#12-profiles-the-person-chooses))
  - Why tasks share one profile ([BROWSER_SESSION_ISOLATION](BROWSER_SESSION_ISOLATION.md#11-why-tasks-share-one-profile))
  - Importing sign-ins from another browser ([BROWSER_SESSION_ISOLATION](BROWSER_SESSION_ISOLATION.md#10-importing-sign-ins-from-another-browser))
- **Vault**: the browser's password manager ([BROWSER_VAULT_DESIGN](BROWSER_VAULT_DESIGN.md#1-overview))
  - Filling without the model seeing values, and how leaks are blocked ([BROWSER_VAULT_DESIGN](BROWSER_VAULT_DESIGN.md#5-paths-that-keep-values-away-from-the-model))
  - Per-item confirmation, site binding, usage log and auto-lock ([BROWSER_VAULT_DESIGN](BROWSER_VAULT_DESIGN.md#6-policy-while-the-person-is-away))
  - Settings › Passwords, CSV and QR code import, encrypted backup and CSV export ([BROWSER_VAULT_DESIGN](BROWSER_VAULT_DESIGN.md#81-settings--passwords), [import](../Sources/NativeHarnessClient/Vault/VaultCSVImport.swift))
  - Passkeys Yardlet holds for agents ([BROWSER_VAULT_DESIGN](BROWSER_VAULT_DESIGN.md#41-what-to-store), [enrollment](../Sources/NativeHarnessClient/Vault/VaultPasskeyEnrollment.swift))
  - Built-in authenticator ([BROWSER_VAULT_DESIGN](BROWSER_VAULT_DESIGN.md#14-two-step-verification-for-the-person-a-built-in-authenticator))
  - Strong password suggestions ([BROWSER_VAULT_DESIGN](BROWSER_VAULT_DESIGN.md#15-strong-password-suggestions))
  - Finding and picking an item ([BROWSER_VAULT_DESIGN](BROWSER_VAULT_DESIGN.md#16-finding-and-picking-an-item))
  - Multi-step sign-ins ([BROWSER_VAULT_DESIGN](BROWSER_VAULT_DESIGN.md#17-sign-ins-in-steps-and-fields-beside-the-username))
  - Addresses and payment cards ([BROWSER_VAULT_DESIGN](BROWSER_VAULT_DESIGN.md#18-addresses-and-payment-cards-for-the-person))
  - Agents signing in by themselves, and two-factor setups they find ([sign-in](BROWSER_VAULT_DESIGN.md#19-agents-sign-in-by-themselves), [two-factor](BROWSER_VAULT_DESIGN.md#20-two-factor-setups-an-agent-finds))
  - Turning it off and removing it ([BROWSER_VAULT_DESIGN](BROWSER_VAULT_DESIGN.md#9-turning-it-on-and-off-and-removing-it))

## Agent tools and connectors

- **Yardlet MCP server** (`yardlet-mcp`) and how each harness gets it ([overview](AGENT_BROWSER_TOOLS.md#1-overview), [injection](AGENT_BROWSER_TOOLS.md#3-injection-per-harness))
  - Browser tools ([AGENT_BROWSER_TOOLS](AGENT_BROWSER_TOOLS.md#2-tools))
  - Vault tools: fill a credential, hand off to the person ([AGENT_BROWSER_TOOLS](AGENT_BROWSER_TOOLS.md#vault-tools))
  - Task suggestion tools ([AGENT_BROWSER_TOOLS](AGENT_BROWSER_TOOLS.md#task-suggestion-tools))
  - Widget tool ([AGENT_BROWSER_TOOLS](AGENT_BROWSER_TOOLS.md#widget-tool))
  - Simulator tools ([AGENT_BROWSER_TOOLS](AGENT_BROWSER_TOOLS.md#simulator-tools))
  - Session tools: read, message and start tasks, run subagents ([AGENT_BROWSER_TOOLS](AGENT_BROWSER_TOOLS.md#session-tools))
  - Terminal tool ([AGENT_BROWSER_TOOLS](AGENT_BROWSER_TOOLS.md#terminal-tool))
  - Settings tools ([AGENT_BROWSER_TOOLS](AGENT_BROWSER_TOOLS.md#settings-tools))
  - Scheduled-task tools ([AGENT_BROWSER_TOOLS](AGENT_BROWSER_TOOLS.md#scheduled-task-tools))
  - Approvals and where the browser may go ([approvals](AGENT_BROWSER_TOOLS.md#approvals), [navigation](AGENT_BROWSER_TOOLS.md#where-the-browser-goes))
- **Yardlet instructions** added to the tasks Yardlet starts ([code](../Sources/NativeHarnessClient/AgentTools/YardletInstructions.swift))
- **Connectors**: remote MCP servers signed in once and offered to every harness ([CONNECTORS](CONNECTORS.md#1-overview))
  - Connection types ([CONNECTORS](CONNECTORS.md#2-connection-types))
  - Directory, public registries and programs on this computer ([CONNECTORS](CONNECTORS.md#3-directory))
  - What harnesses see, and live tool lists ([seen](CONNECTORS.md#4-what-harnesses-see), [live](CONNECTORS.md#5-tool-lists-of-running-tasks))
  - Harnesses' own servers and claude.ai account connectors ([CONNECTORS](CONNECTORS.md#6-harnesses-own-servers))
  - MCP Code Mode ([CONNECTORS](CONNECTORS.md#mcp-code-mode))
  - Google: Gmail, Calendar, Drive, Analytics and more ([CONNECTORS](CONNECTORS.md#9-google))
  - Apple: App Store Connect, the Mac's calendars, reminders and contacts, Xcode ([CONNECTORS](CONNECTORS.md#10-apple))
  - Microsoft 365 ([CONNECTORS](CONNECTORS.md#17-microsoft-365))
  - Slack, GitHub sign-in and mail over IMAP ([Slack](CONNECTORS.md#11-slack), [GitHub](CONNECTORS.md#12-github-sign-in), [IMAP](CONNECTORS.md#18-mail-over-imap))
  - MCP Apps views ([CONNECTORS](CONNECTORS.md#19-mcp-apps))
  - Settings › Connectors and per-task switches ([CONNECTORS](CONNECTORS.md#7-ui))
- **External agent bridge**: other agents on this computer use Yardlet through `yardlet-mcp --external-client` ([EXTERNAL_AGENT_BRIDGE](EXTERNAL_AGENT_BRIDGE.md))

## Computer use and simulators

- **Computer Use**: read-only Mac screen tools through a helper app, with app tiers ([COMPUTER_USE](COMPUTER_USE.md))
- **Simulators**: iOS simulators, Android emulators and adb devices in a side panel tab ([SIMULATOR](SIMULATOR.md))
  - Installing and removing what it needs ([install](SIMULATOR.md#installing-what-is-missing), [remove](SIMULATOR.md#removing-what-yardlet-installed))
  - Devices shared across tasks, and copies ([SIMULATOR](SIMULATOR.md#several-tasks-and-one-device))

## Mail, calendar and schedules

- **Mailbox**: Gmail, Outlook and IMAP inboxes, off by default ([MAILBOX](MAILBOX.md))
  - Links open in the mailbox's own browser tab ([MAILBOX](MAILBOX.md#links))
  - Ask an agent about a thread ([MAILBOX](MAILBOX.md#ask-an-agent))
- **Calendar**: Google, Outlook and Mac calendars, off by default ([CALENDAR](CALENDAR.md))
  - Today's events on the home desk ([CALENDAR](CALENDAR.md#on-the-desk))
- **Scheduled tasks**: run while Yardlet is open, with catch-up of missed runs ([README](../README.md#known-limitations), [screens](../Sources/NativeHarnessClient/Views/Schedules))
- **Keeping the computer awake**: while tasks work, screen unlocked, and on the Mac lid closed ([SLEEP_PREVENTION](SLEEP_PREVENTION.md))

## Remote access and platforms

- **Remote protocol** ([REMOTE_PROTOCOL](REMOTE_PROTOCOL.md))
  - Pairing, linking through an account and per-device permissions ([pairing](REMOTE_PROTOCOL.md#12-v2-pairing), [permissions](REMOTE_PROTOCOL.md#1528-per-device-permissions))
  - Direct paths, same-network discovery and Tailscale ([REMOTE_PROTOCOL](REMOTE_PROTOCOL.md#11-v2-transport))
  - End-to-end encrypted relay ([REMOTE_PROTOCOL](REMOTE_PROTOCOL.md#14-relay))
  - Push notifications ([REMOTE_PROTOCOL](REMOTE_PROTOCOL.md#16-push-notifications))
  - Notifications ring on the device in use: the computer touched last, else the phone ([REMOTE_PROTOCOL](REMOTE_PROTOCOL.md#18-yardlet-as-a-client))
  - What a remote device can do: tasks, approvals, review, files, terminals, schedules, settings, mail and calendar ([REMOTE_PROTOCOL](REMOTE_PROTOCOL.md#15-v2-requests-and-fields))
- **Another computer's tasks** in a window of their own ([REMOTE_PROTOCOL](REMOTE_PROTOCOL.md#18-yardlet-as-a-client))
- **iPhone app** ([README](../README.md#phone-app))
- **Windows app**: what it does, where it keeps data, its shortcuts and how it differs from the Mac ([WINDOWS_APP](WINDOWS_APP.md))
  - How it is built, installed and updated ([app](PLATFORM_PORTABILITY.md#the-windows-app), [install](PLATFORM_PORTABILITY.md#installing-and-updating-the-windows-app))
- **Linux host** without screens (`yardlet host`) ([LINUX_HOST](LINUX_HOST.md))

## App settings

- **Appearance**: theme, accent, color presets, interface and code font size ([DESIGN_SYSTEM](DESIGN_SYSTEM.md#custom-appearance))
- **Keyboard shortcuts** ([Mac](DESIGN_SYSTEM.md#mac-keyboard-shortcuts), [Windows](WINDOWS_APP.md#keyboard-shortcuts)) and the send shortcut ([code](../Sources/NativeHarnessClient/Domain/AppPreferences.swift))
- **Notifications**: turn completion, permission requests, questions, mail (chosen for each account) and personal agent messages ([code](../Sources/NativeHarnessClient/AppModel+SystemNotifications.swift))
- **Language, menu bar and launch at login** ([code](../Sources/NativeHarnessClient/Domain/YardletSettings.swift))
- **App updates** and uninstalling ([README](../README.md#updates), [uninstall](../README.md#uninstall))
- **Private feedback** from the app ([code](../Sources/NativeHarnessClient/Presentation/PrivateFeedback.swift))
- **Privacy and macOS permissions** ([privacy](../README.md#privacy), [permissions](../README.md#permissions))

## Architecture, security and performance

- **Targets, layers and where a change starts** ([ARCHITECTURE](ARCHITECTURE.md#targets-and-layers))
- **Checks that only tighten**: source rules such as engine portability and harness branching ([ARCHITECTURE](ARCHITECTURE.md#checks-that-only-tighten))
- **Engine portability** across macOS, Windows and Linux ([PLATFORM_PORTABILITY](PLATFORM_PORTABILITY.md#engine-and-platform-layers))
- **Design system**: tokens and component contracts ([DESIGN_SYSTEM](DESIGN_SYSTEM.md))
- **Performance bench** and main-thread budgets ([PERFORMANCE_BENCH](PERFORMANCE_BENCH.md))
- **Helper boundaries**: browser host signing and parent launch constraint, lid helper ([browser host](BROWSER_HOST.md#9-security), [lid helper](SLEEP_PREVENTION.md#keep-tasks-working-with-the-lid-closed))
- **Agent tool and connector security limits** ([tools](AGENT_BROWSER_TOOLS.md#6-security-and-limits), [connectors](CONNECTORS.md#14-security-and-limits), [vault threat model](BROWSER_VAULT_DESIGN.md#7-threat-model))
