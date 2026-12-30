# Yardlet

[![CI](https://github.com/zzunkie/yardlet/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/zzunkie/yardlet/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/zzunkie/yardlet?label=release)](https://github.com/zzunkie/yardlet/releases/latest)
[![License: MIT](https://img.shields.io/github/license/zzunkie/yardlet)](LICENSE)
[![macOS 15+](https://img.shields.io/badge/macOS-15%2B-000000?logo=apple&logoColor=white)](#requirements)

English | [한국어](docs/i18n/README.ko.md) | [日本語](docs/i18n/README.ja.md) | [简体中文](docs/i18n/README.zh-CN.md) | [繁體中文](docs/i18n/README.zh-TW.md) | [Español](docs/i18n/README.es.md) | [Deutsch](docs/i18n/README.de.md) | [Français](docs/i18n/README.fr.md) | [Português](docs/i18n/README.pt-BR.md)

**The lightest desktop app for coding agents.**
Yardlet is a native macOS Agentic Development Environment (ADE) and coding agent multiplexer that runs the real agent CLIs you already use, Codex, Claude Code, OpenCode, Antigravity CLI and others, side by side in one window of projects and tasks, each with the loop, sign-in and session history it already has. By default it adds no agent layer of its own: no hooks, no wrappers around the agent commands, and nothing written into the agents' settings (see [Off by default](#off-by-default)).

```sh
brew install --cask zzunkie/tap/yardlet
```

[Download for Mac (Apple silicon)](https://dl.yardlet.app/readme/arm64) · [Intel (.dmg)](https://dl.yardlet.app/readme/x86_64) · [Website (yardlet.app)](https://yardlet.app) · [Releases](https://github.com/zzunkie/yardlet/releases/latest)

[![Watch the 36-second Yardlet demo (with audio)](docs/images/demo-cover.jpg)](https://yardlet.app/?demo=1)

Yardlet is written in Swift and SwiftUI; it is not a web view. It uses 53 MiB of memory at rest after a
first launch and 214 MiB with ten tasks streaming at once, not counting the agents' own CLIs (Yardlet
0.11.10 on an M1 Pro MacBook Pro with macOS 15.6, November 2026). It does not replace the agents or
proxy their accounts: it starts the CLI you already use, with the account you already signed in to.

This page describes the Mac app; [Install](#install) also covers the Windows app and the Linux host. The Windows app in this repository has the same engine and screens of its
own; [Yardlet on Windows](docs/WINDOWS_APP.md) says what it does, where it keeps data, its keyboard shortcuts
and how it differs.

Most of us will end up with an agent workbench of our own. Yardlet began as one, built for working with
several agents and accounts every day, and it is shared for anyone who doesn't have one yet.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/main-dark.png">
  <img alt="A Codex task in Yardlet: the conversation, with the changes, pull request checks, progress and settings beside it" src="docs/images/main-light.png">
</picture>

## What it does

- **One window for every agent.** Codex, Claude Code, OpenCode, Cursor Agent, Antigravity CLI,
  Kimi Code, Grok Build, Kiro CLI, Pi and others share the same sidebar, conversation view, composer and
  approval cards. Controls stay in the same place; the choices and values come from each agent.
- **Sessions stay where the agent keeps them.** Codex runs against your normal `CODEX_HOME` and
  Claude Code against its own store, so a session started in Yardlet resumes in the original app or
  CLI, and the other way round. Yardlet keeps only its own index, drafts and reading state.
- **Stop whenever you like.** By default Yardlet writes nothing into the agents' own configuration; it hands
  them its tools when it starts them. Quit it or remove it, and each agent, its sign-in and its
  sessions are as they were, ready in the original app or CLI (see [Uninstall](#uninstall)).
- **Several accounts.** Register more than one account per provider and start a task on the one
  with quota left; Yardlet shows each account's session and weekly limits, plus token usage read from
  the agents' own transcripts on your Mac, by day, model, project and task (see [Token usage](docs/TOKEN_USAGE.md)).
- **Review the work.** Diffs of the last turn, file restore and fork, a pull request tab with checks
  through your own `gh`, a terminal, and a files pane next to the conversation.
  Local file previews include images (including animation), PDFs, and movies and audio supported by macOS.
  Movies and audio start paused and stop when you leave the preview; videos fit the pane without enlargement.
- **Connectors for every agent.** Gmail, Google Calendar and Google Drive through Yardlet's
  built-in MCP server on your Mac, GitHub, Slack, and dozens of remote MCP services that connect
  with one sign-in. A connector set up once is offered to the agents you run, and can be turned off
  per task.
- **Built-in browser.** A Chromium panel the agents can drive through browser tools while you watch.
- **iOS simulators, Android emulators and Android devices.** A Simulator tab in the side panel shows your
  Xcode simulator, your Android SDK emulator or any phone reachable via adb live, and forwards your clicks,
  trackpad and keyboard input without opening Simulator.app or an emulator window (see [Simulators](docs/SIMULATOR.md)).
- **Personal agents.** Chat with your existing ChatGPT dots alongside coding tasks, with saved drafts
  and native file previews. The account stays with its Codex runtime; no browser needs to stay open
  (see [Personal agents](docs/PERSONAL_AGENTS.md) for current limits).
- **Scheduled tasks** that run while Yardlet is open, and session tools that let one task read,
  message or start another.
- **Another computer's tasks.** Pair Yardlet on another Mac or Windows PC once with a link from Settings ›
  Remote, then follow and drive its tasks in a window of their own (File › Connect to Mac…), on the same
  network, over Tailscale or through the end-to-end encrypted relay. Sign-ins and sessions stay on the
  computer that runs them.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/review-dark.png">
  <img alt="Reviewing a task's changes: the diff of a file opens in a pane next to the conversation" src="docs/images/review-light.png">
</picture>

## Off by default

These options reach past what Yardlet otherwise leaves alone, so each stays off until you turn it on,
and turning it off undoes it.

- **Send now in Antigravity tasks (experimental)** (Settings > General): a message sent while an
  Antigravity task works reaches it at its next step. While it is on, Yardlet adds a plugin folder under
  `~/.gemini/config/plugins/` that `agy` reads in every conversation, including outside Yardlet; turning it
  off removes the folder, whereas removing Yardlet alone does not.
- **Keep tasks working with the lid closed** (Settings > General): registers a helper that runs as root
  and keeps the Mac awake with its lid closed while tasks work (see [Permissions](#permissions)). Turn
  it off before removing Yardlet, as macOS keeps an app's background item after the app is deleted.

## Requirements

- macOS 15 or later, on Apple silicon or Intel. The Intel version is new and has limits of its own
  (see [Known limitations](#known-limitations)).
- At least one agent CLI installed and signed in, for example `codex` or `claude`. Yardlet uses the
  CLI's own sign-in and never copies it from other apps.
- Windows (Preview): Windows 11 on an x64 PC. Review and worktrees need Git for Windows.
- Linux host (Preview): Linux on x86_64 or aarch64 with glibc 2.35 or later, libcurl and SQLite. It
  has no desktop app yet: you use its tasks from the Mac app, the Windows app or the phone app.

## Install

Download the notarized disk image for
[Apple silicon (M1 or later)](https://dl.yardlet.app/readme/arm64) or an
[Intel Mac](https://dl.yardlet.app/readme/x86_64) (earlier versions and checksums are on
[Releases](../../releases)). Open it and drag Yardlet to Applications. Or install it with [Homebrew](https://github.com/zzunkie/homebrew-tap),
which picks the one for your Mac:

```sh
brew install --cask zzunkie/tap/yardlet
```

Either way, Yardlet then updates itself (see [Updates](#updates)).

The `main` branch can be ahead of the latest release, so a feature described in this repository may
not be in the app you installed yet. **Yardlet > About Yardlet** shows the installed version, and
[Releases](../../releases) lists what each version contains.

To build from source, see [Development](#development).

### Windows (Preview)

Download `YardletApp-win-Setup.exe` from [Releases](../../releases/latest). It installs Yardlet for your
Windows user without administrator rights and keeps it updated. `YardletApp-win-Portable.zip` on the same
page needs no installing: extract all of it into a folder of your own and open `Yardlet.exe` there. It updates
itself too, unless **Settings > General > Automatically check for updates** is off. What the Windows app does and how it differs from the Mac is in
[Yardlet on Windows](docs/WINDOWS_APP.md).

### Linux host (Preview)

On Linux, Yardlet runs headless, with no desktop app yet: `yardlet host` runs the agent CLIs installed on
a server, a virtual machine or a computer that stays on, and you work with its tasks from the Mac app, the
Windows app or the phone app. It installs for your own account, without root:

```sh
curl -fsSL https://github.com/zzunkie/yardlet/releases/latest/download/yardlet-host-install.sh | sh
yardlet host service install
yardlet host pair
```

`yardlet host service install` keeps it running as a systemd user service, and `yardlet host pair` shows a
QR code and a link that pair a device with it. Updating, removing and the other commands are in
[The Linux host](docs/LINUX_HOST.md).

### Updates

Yardlet updates itself with [Sparkle](https://sparkle-project.org). Every four hours it reads
`https://yardlet.app/appcast.xml` (`appcast-x86_64.xml` in the Intel version, which updates to the Intel
version); a newer version downloads in the background and is installed when
Yardlet quits. Once it is ready, **Restart to update** shows above the account button and in the menu
bar menu. **Yardlet > Check for Updates…**, the same item in the account menu, or **Restart to update**
checks now, or brings back an update already found, and offers **Install and Relaunch**. With
tasks running, Yardlet then asks whether to **Restart When Tasks Finish**, **Install and Restart** now
(tasks stop, and those that can continue pick up after the restart) or **Cancel**. While it waits, the
Yardlet menu shows **Waiting to Update**, and **Cancel Update** leaves the update for the next quit or
for the next **Install and Relaunch**, which asks again.
Turn off **Settings > General > Automatically check for updates** and Yardlet asks for nothing until
you check yourself.

An update installs only if it is signed with the release key built into Yardlet and with the same
Developer ID, and the download is checked against the release key before it is opened. Sparkle keeps its settings in Yardlet's own preferences (keys starting with `SU`) and
downloads under `~/Library/Caches/com.zzunkie.yardlet/org.sparkle-project.Sparkle/`. It installs no
login item, launch agent or system helper: its installer runs only while an update is put in place.

### Uninstall

On Windows, see [Installing, updating and removing](docs/WINDOWS_APP.md#installing-updating-and-removing). On a Mac:

Quit Yardlet and move it to the Trash, or run `brew uninstall --cask zzunkie/tap/yardlet`. Your
agents, their sign-ins and their sessions do not change. If **Settings > General > Keep tasks
working with the lid closed** is on, turn it off first: macOS keeps an app's background item after
the app is deleted. It has nothing left to run then, and you can also turn Yardlet off in **System
Settings > General > Login Items & Extensions**. Turn off **Send now in Antigravity tasks
(experimental)** too if it is on, which removes its plugin folder from `~/.gemini/config/plugins/`.
To keep passwords saved in Yardlet, use **Export** in **Settings > Passwords** first: an encrypted
backup that Yardlet can re-import, or a CSV file for another password manager (passkeys are not exported). To
remove Yardlet's own data as well:

- `~/.yardlet` (task list, drafts, reading state) and `~/Library/Application Support/Yardlet`
  (browser profiles, staged updates). `brew uninstall --zap --cask zzunkie/tap/yardlet` removes
  these together with Yardlet's caches and preferences.
- `~/Library/Logs/Yardlet`, which holds the hang log described under Privacy.
- `Yardlet Agents` in your user cache folder (`open "$(getconf DARWIN_USER_CACHE_DIR)"`), the copy of the
  helper agents run under.
- In Keychain Access, the items whose name starts with `Yardlet` (connector sign-ins, the phone
  remote, the password vault), and `Chromium Safe Storage` if you do not use Chromium itself.
- Yardlet's entries in **System Settings > Privacy & Security**.

## Privacy

No server receives your work. The only usage data the app sends is an anonymous active count: a signed Mac release,
or a released Windows copy, that has been open for 5 minutes posts its platform (`macos` or `windows`),
architecture, Yardlet version and three yes-or-no flags to `yardlet.app/_p`, at most once per UTC day and only
when it is the app's first report of that day, ISO week or month. It carries no device or install ID, account or conversation, and the server stores no IP
address ([relay/README.md](relay/README.md#edge-worker)). The app keeps only the last reported day, week and
month. Turn it off in **Settings > General > Send anonymous usage counts**, which also forgets those three;
development builds, QA runs and CI never send it.
Task metadata, drafts and reading caches live under `~/.yardlet`, on Windows mostly under `%LOCALAPPDATA%\Yardlet`
([Where it keeps data](docs/WINDOWS_APP.md#where-it-keeps-data)); agent sessions stay in each agent's own store.

If you pair a phone or another Mac with the remote and it is away from your network, its end-to-end encrypted messages pass
through Yardlet's relay at `relay.yardlet.app`, which cannot read them and stores none
([relay/README.md](relay/README.md)). The Mac also reaches the same relay at `yardlet-relay-pages.pages.dev`, which
is often closer, and keeps whichever answers first. Connector sign-ins are kept in the
macOS Keychain, on Windows in files sealed for your Windows account, and connector calls go straight from your
computer to the service. What an agent reads through a connector is sent to that agent's provider under your account
with it. On Windows, Yardlet's browser is Microsoft's WebView2, whose SmartScreen may send addresses you visit and
files you download to Microsoft to check them.

The update check, every four hours, asks `yardlet.app` for the appcast with Yardlet's and Sparkle's versions in its user agent and
sends no system profile; updates download from GitHub Releases. On Windows the check asks GitHub instead. On their side, Yardlet's servers count
what reaches them anyway, anonymously: relay connections and pushes, remote sign-ins and registered Macs,
update checks by Yardlet version and architecture, and downloads through `dl.yardlet.app` by link and
architecture. The counts hold no IP address, device, account, room or message
([relay/README.md](relay/README.md#what-is-counted)). Feedback you write and send from the app goes
privately to the Yardlet team by email, with what the window shows it will include (the app version and
screen, and for a problem report the macOS or Windows version, agent and error code). You can review the redacted
error summary and choose whether to include it. To receive a reply, enter your email address.
The relay forwards the report, keeps no copy and stores no IP address
([relay/README.md](relay/README.md#feedback)).

When Yardlet's main thread stays busy for more than 250 ms, it writes the time and the stack (function names only) to
`~/Library/Logs/Yardlet/hangs.log`, with earlier entries in `hangs.1.log` to `hangs.4.log`, kept to
about 20 MB in all and sent nowhere;
`defaults write com.zzunkie.yardlet Yardlet.debug.hangLog -bool NO` turns it off from the next
launch. See the [privacy policy](https://yardlet.app/privacy.html).

## Permissions

Yardlet is not sandboxed. The agents it starts run as you, as they would in a terminal, under their
own approval and sandbox settings. Yardlet uses the access below only for the feature named, and
macOS asks you the first time:

- **Camera and microphone:** a site you allow in the built-in browser, or a program in the terminal.
- **Bluetooth and USB:** passkeys from your phone or tablet, and security keys, in the built-in
  browser.
- **Automation (Apple Events):** a program in the terminal that asks to control another app.
- **Calendars, Reminders and Contacts:** the Apple Calendar, Reminders and Contacts connectors, once
  you turn them on.
- **Local network:** your phone finding this Mac on the same Wi-Fi, when the phone remote is on.

Agents ask as **Yardlet Agents**. The agents Yardlet starts, Claude Code among them, and the local MCP
servers it starts for them do not use the permissions you gave Yardlet: they ask as Yardlet Agents, which
carries the same kinds of access listed above for commands. macOS asks the first time an agent needs a
permission, such as a project folder on your Desktop, lists Yardlet Agents apart from Yardlet in
**System Settings > Privacy & Security**, and keeps what you allowed when an agent's CLI updates itself.
Programs you run in the terminal ask as Yardlet, as they would in Terminal.

Five helpers in the app bundle do work outside the main process:

- **The browser host** runs the built-in Chromium (CEF) browser in its own processes, with its
  profiles under `~/Library/Application Support/Yardlet`.
- **`yardlet-mcp`** is a small stdio MCP server that Yardlet adds to each agent session it starts,
  through that agent's per-session option, never its settings files. It forwards the agent's calls
  to browser tools, connectors and session tools to the running Yardlet over a local socket.
- **Yardlet Agents** starts the agents (see above). It runs from a copy in your user cache folder, which
  it checks against its own signature, and runs only what the Yardlet that started it asks for.
- **Yardlet Computer Use** runs only while **Settings > General > Computer Use** is on, which it is not
  by default. It reads other apps' windows for the agents, in the apps you allow in each task, and holds
  the Accessibility and Screen Recording permissions that needs, so Yardlet and the agents never do. It
  takes requests only from the Yardlet it sits in and ends after ten idle minutes
  ([COMPUTER_USE](docs/COMPUTER_USE.md)).
- **The lid helper** runs only while **Settings > General > Keep tasks working with the lid closed**
  is on, which it is not by default. It is a launch daemon that runs as root, because the system
  setting that keeps a Mac awake with its lid closed requires root. It turns that setting on only while
  tasks are working, and puts it back when they finish, when Yardlet quits or crashes, and whenever
  the Mac starts. Turning the option off unregisters the helper.

## Known limitations

- The Intel version is new. It has been tried on one Intel Mac, a 2018 Mac mini with Intel UHD
  Graphics 630 on macOS 15.8, where it starts, streams a task and draws the built-in browser; other
  Intel graphics (Iris, AMD Radeon) and macOS 26 on Intel have not been tried. CI starts it on Intel
  macOS 15 and 26 every night and when a change touches how the bundle is built, but those Macs have
  only a virtual GPU, on which the built-in browser often stops before it draws. If you use Yardlet
  on an Intel Mac, please tell us how it goes, especially if the built-in browser closes or stays
  blank: open a
  [bug report](../../issues/new?template=bug_report.yml) with "Intel" selected, or leave a note in
  [Discussions](../../discussions).
- On Intel Macs the built-in browser plays no H.264 video or AAC audio, such as many sites' MP4
  videos; WebM video (VP9, AV1) plays. The Intel version uses CEF's own Chromium build, which leaves
  those codecs out; the Apple silicon version has them.
- Connectors, browser tools and session tools reach Codex, Claude Code and the agents that use ACP
  (OpenCode, Antigravity CLI, Kimi Code, Grok Build, Hermes, Kiro CLI). Cursor Agent, Pi and Muse Code have
  no way to add an MCP server to one session, so their tasks run without them.
- Scheduled tasks run only while Yardlet is open. A run missed while it was closed runs once when it
  opens again, within 7 days. A run that continues a busy task waits for it to become available:
  a one-time run for up to 24 hours after its scheduled time, a repeating run until its next run is
  due or 24 hours pass, whichever comes first. Manual runs skip busy tasks. After the computer wakes, a
  due run waits 15 seconds of awake time and until the agent's website resolves. A new task whose agent
  could not reach its service before the first message does not count toward the three failures that
  turn a schedule off: its run tries again once the network is back, up to three times.
- The built-in browser cannot use passkeys saved in iCloud Keychain
  ([docs/BROWSER_HOST.md](docs/BROWSER_HOST.md)).
- Personal agents have limits of their own ([docs/PERSONAL_AGENTS.md](docs/PERSONAL_AGENTS.md)).
- Yardlet is maintained by one person, and only the latest release receives fixes
  ([SECURITY.md](SECURITY.md)).

## Roadmap and feedback

What's being worked on and what comes next is on the [roadmap](https://github.com/users/zzunkie/projects/1),
and each release gathers its work in a [milestone](https://github.com/zzunkie/yardlet/milestones).
Report bugs and ideas in [issues](https://github.com/zzunkie/yardlet/issues/new/choose), ask questions in
[Discussions](https://github.com/zzunkie/yardlet/discussions), and see [CONTRIBUTING.md](CONTRIBUTING.md)
to send a pull request. **Help > Report a Problem…**, and the same item in an error's details, opens the bug
report form in your browser with the Yardlet, macOS and agent CLI versions filled in, and an error's
message with your home folder, user name and email addresses taken out. Nothing is sent until you submit
the form on GitHub. **Help > Show Diagnostic Logs** opens Yardlet's log folders for you to choose what to attach.

## License

[MIT](LICENSE). Bundled third-party software and marks are listed in
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). Product names and logos of the supported agents
belong to their owners; Yardlet is not affiliated with or endorsed by them.

## Development

Building the Mac app needs Xcode 27.1 or later (Swift 6.4); Xcode 26 cannot compile Yardlet. The Windows
app builds on Windows, with the commands in [Windows/README.md](Windows/README.md#building-and-testing).

```bash
swift build --build-system native
./scripts/test-fast.sh
swift run --build-system native NativeHarnessClient
```

The default build system also compiles SwiftTerm's Metal shaders and stops when the Metal toolchain
is not installed; `--build-system native` builds without it. `scripts/test-fast.sh` runs every test
except renders, QA fixtures and performance runs, as CI does for each pull request that changes more
than documents;
`scripts/test-fast.sh --excluded` runs only those, as CI does every night on `main`, and
`swift test --build-system native` runs them all. A drop test among the excluded ones reads Yardlet's
task type, which Launch Services knows once a Yardlet app has been opened on the Mac.

For a normal registered macOS application bundle during development:

```bash
./scripts/build-app.sh
open .build/Yardlet.app
```

To update the installed app from inside Yardlet (for example, from a Yardlet task that works on
Yardlet itself), build a release bundle and stage it, then choose **Yardlet > Install Update…**. A
bundle built without Sparkle's feed and key (see [Releases](#releases)) has this item instead of
Check for Updates…, and makes no update request:

```bash
./scripts/build-app.sh release && ./scripts/stage-update.sh
```

Staging verifies the bundle and copies it to `~/Library/Application Support/Yardlet/Updates/Pending`;
it never touches the installed app. Install Update… asks for confirmation, quits Yardlet through the
normal quit path (which warns about running tasks), and a detached installer swaps the bundle once the
app has exited, keeps the previous one in `Updates/Previous`, and reopens Yardlet. Tasks, drafts and
history live outside the bundle. The installer log is `Updates/install.log`.

Install Update… moves forward, or to another build with the same build number (`CFBundleVersion`): a staged
build with a lower one than the installed app is refused when it is staged, when it would be offered, and
again by the installer. To go back to an earlier build, replace the app yourself; the previous bundle is in
`Updates/Previous`. While tasks run, Install Update… also offers **Restart When Tasks Finish**: Yardlet
waits until no task or subagent has run for a few seconds, checks that the staged build is still the one
chosen, and installs through the same quit; the Yardlet menu shows the wait and **Cancel Update** ends it.

Yardlet shows a staged build without being asked, as the Claude app shows a downloaded update: **Restart to
update** above the account button at the bottom of the sidebar, and the same line above Quit in the menu bar
menu, both opening Install Update…. It looks when the window opens, when Yardlet comes to the front and once
a minute, and only checks that the staged build is Yardlet's, not the one installed and not an earlier build; the
signature is checked when you install. A build that updates with Sparkle does not look.

The bundle script uses SwiftPM's native build engine to retain its established resource layout.
On toolchains that default to Swift Build, use `swift test --build-system native` for the same
pipeline. Set `YARDLET_BUILD_SYSTEM` to override the engine used by the bundle script.

For small changes, `./scripts/test-fast.sh` runs every test except the windowless renders, QA
fixtures and performance runs (about 3 minutes after the build; the whole suite takes about 15
minutes serially). It runs XCTest's tests in batches of up to 64, each batch in one xctest process
and four processes at a time (`scripts/xctest-batches.py`), where `swift test --parallel` would
start a process for every test. A test whose process crashes fails, and the rest of its batch runs
again in a new process. Run the whole suite before a release.

`scripts/test-fast.sh`, `scripts/build-app.sh`, `scripts/build-cef.sh` and the performance bench
first wait for a lock that every checkout on the Mac shares, `~/Library/Caches/yardlet-heavy-build.lock`,
so builds and test runs started together take turns instead of running side by side, and all but
the bench run at low priority while they hold it (`scripts/heavy-lock.sh`). CI does not wait. To take turns
with them, run a build of your own the same way:
`nice -n 10 /usr/bin/lockf -t 21600 ~/Library/Caches/yardlet-heavy-build.lock swift build --build-system native`.

A new worktree builds everything once. Copying another checkout's `.build` into it does not help: the build
records absolute paths, so the copy fails or compiles everything again. Switching branches in a worktree that
has already been built compiles only what differs. Leave `-j` off: SwiftPM writes its value into every
module's compile command, so a build that uses another one can emit every module again.

`./scripts/perf-bench/run.sh --build` runs the performance bench: fixed scenes of the whole app (launch,
idle, streaming, a long Codex history, a long sidebar, browser tabs) in a QA copy off the screen, and the
test suite's benchmarks, compared with the previous run on the same Mac. See
[docs/PERFORMANCE_BENCH.md](docs/PERFORMANCE_BENCH.md).

`./scripts/simulator-qa/run-check.sh` checks the simulator host (the helper that shows and drives iOS
simulators) against a simulator it makes for the run, boots without a window and deletes afterwards, even
when the check fails. It needs Xcode with an iOS simulator runtime and leaves other simulators alone.
`./scripts/simulator-qa/run-panel-check.sh` checks the Simulator tab the same way in a QA copy of the app
launched in the background, and calls the agents' simulator tools through that copy's `yardlet-mcp`
([docs/SIMULATOR.md](docs/SIMULATOR.md), "Checking it").

`./scripts/simulator-qa/run-android-check.sh` and `./scripts/simulator-qa/run-android-panel-check.sh` check the
Android screen and the Simulator tab with an Android emulator, using an AVD they create in a folder of their own and
delete afterwards (the panel check also connects it over `adb connect`, as a device on the network); they need the
Android SDK with an installed system image and leave other emulators, devices and the adb server alone.
`./scripts/simulator-qa/run-android-install-check.sh` installs the Android SDK for real through the tab into a temporary
home and removes it again (about 2.3 GB), and `./scripts/simulator-qa/run-android-device-check.sh <serial>` checks the
tab with a real phone on USB that is awake and unlocked, opening only Settings on it.

Bundles include the in-window browser (Chromium Embedded Framework in a separate browser host
process). The script uses the CEF distribution pinned for the bundle's architecture in
`~/Library/Caches/Yardlet/CEF/`, verifies its hash, and stops with the download command when it is
missing; `YARDLET_DOWNLOAD_CEF=1` downloads it instead. A debug bundle can be built without it with
`YARDLET_WITHOUT_CEF=1`; `swift build`, `swift run`, and `swift test` never need CEF and fall back to
the WebKit preview. See [docs/BROWSER_HOST.md](docs/BROWSER_HOST.md).

Bundles also carry the scrcpy server that shows Android emulators' screens: the script downloads the pinned
release into `~/Library/Caches/Yardlet/scrcpy/` the first time and checks its SHA-256 on every build
([docs/SIMULATOR.md](docs/SIMULATOR.md), "The screen").

The bundle is built for the Mac that builds it. `YARDLET_ARCHS=x86_64` builds it for Intel Macs, with
the Intel CEF build. `YARDLET_ARCHS="arm64 x86_64"` builds a universal bundle, each executable joined
with `lipo`; it is a debug bundle built with `YARDLET_WITHOUT_CEF=1`, since each CEF build has one
architecture. CI builds the release bundle of each architecture in a disk image, starts it on macOS 15
on Apple silicon and on Intel and on macOS 26 on Intel, and opens the browser panel there with a debug
bundle of the same architecture (`.github/workflows/launch.yml`): every night on `main`, by hand, and
on pushes and pull requests that change how the bundle is built. On Intel the browser check only reports: GitHub's Intel
Macs have a virtual GPU on which Chromium often cannot start drawing.

An API that a newer SDK adds without marking it newer than macOS 15 links strongly, and the app stops
before `main` on a macOS 15 release that lacks it. `./scripts/check-macos-symbols.sh <app> <SDK>`
checks a bundle's imports from macOS against an older SDK; CI checks them against the macOS 15.0 SDK
of Xcode 16.0, since its macOS 15 images run the latest 15.x.

### Phone app

The iPhone app is in `Apps/iOS`, an Xcode project that builds the same `YardletRemote` package target as the
Mac's remote. How to build and run it, with or without a Mac, is in [Apps/iOS/README.md](Apps/iOS/README.md).

### Screenshots and demo videos

Debug builds carry a showcase scene for public screenshots and videos: made-up projects, people and
accounts, in English, with Codex, Claude Code and OpenCode tasks and a pull request whose checks
passed (`--ui-fixture=showcase`). With `--ui-fixture-playback` it plays a round over and over for
recording: beside a running Claude Code task, a Codex task is started on the account with room
left. `scripts/showcase/capture.sh <folder>` takes the stills and the looping videos in light and
dark mode from a QA copy of `.build/Yardlet.app` with its own bundle identifier and temporary home,
then moves that copy to the Trash. It needs the screen unlocked and the Screen Recording permission;
see the script's header for the scenes and file names.

### Signing and notarization

The macOS build resolves SQLite through the SDK and links `/usr/lib/libsqlite3.dylib`, keeping
Developer ID library validation independent of local Homebrew packages.

`build-app.sh` signs ad-hoc by default, as before. To sign with an identity from the keychain
(hardened runtime, each part's entitlements from `Packaging/Entitlements`, inside out through
`scripts/sign-app.sh`), then notarize:

```bash
YARDLET_SIGNING_IDENTITY="Developer ID Application: <name> (<team>)" ./scripts/build-app.sh release
./scripts/notarize.sh --dry-run   # local checks only; nothing is sent
./scripts/notarize.sh             # submit, wait, staple: the app, then .build/Yardlet-<version>.dmg
```

- Once per Mac, store the notary credentials in Terminal; notarytool asks for an app-specific
  password (appleid.apple.com > Sign-In and Security) and keeps it in the login keychain. The scripts
  never handle a password:
  `xcrun notarytool store-credentials yardlet-notary --apple-id <Apple ID email> --team-id <team>`.
  Another profile name goes in `--keychain-profile <name>` or `YARDLET_NOTARY_PROFILE`.
- `notarize.sh` first checks every Mach-O for Developer ID, a secure timestamp, the hardened runtime
  and no `get-task-allow`, and that the profile exists. It submits the app as a zip and staples it,
  puts the stapled app beside a link to /Applications in a disk image (`--output <file.dmg>`), signs
  the image with the app's certificate, submits and staples it, and runs `spctl` on both.
- Entitlements: the Renderer and GPU helpers `cs.allow-jit` (as Chrome's); the browser host Bluetooth
  and USB for passkeys; the app Bluetooth for the host it launches, and Apple Events, microphone,
  camera, calendars and contacts for programs in the terminal, which macOS attributes to Yardlet;
  Yardlet Agents the same privacy entitlements for the agents it starts. Each has its usage string in
  its `Info.plist`.
- Yardlet Agents (`Contents/Helpers/Yardlet Agents.app`) is signed with `<app identifier>.agents` as its
  identifier. It takes each program, with its arguments, environment and folder, from the Yardlet that
  started it, over a local socket. Yardlet gives them only to a process running the helper's own code, by
  its designated requirement; signed by a team, the helper takes them only from the app with that
  identifier signed by the same team. Every agent starts this way, whatever its own signature, and the
  helper runs no program named on its own command line. A build without the helper starts agents as
  Yardlet's own children.
- Yardlet Computer Use (`Contents/Helpers/Yardlet Computer Use.app`) is signed with
  `<app identifier>.computer-use` as its identifier and no entitlements. Yardlet starts it through Launch
  Services and accepts it over a local socket only with that identifier, signed by Yardlet's own team; the
  helper accepts only the app identifier its own name carries, signed by its own team, wherever it sits
  ([COMPUTER_USE](docs/COMPUTER_USE.md), "The helper").
- The lid helper behind Settings › General › "Keep tasks working with the lid closed"
  (`Contents/Helpers/yardlet-lid-helper`, with its launchd property list in
  `Contents/Library/LaunchDaemons`) is signed with its label, `<app identifier>.lid-helper`, as its
  identifier. The app and the helper accept each other only when signed by the same team, and the
  property list's launch constraint (`SpawnConstraint`), whose team `sign-app.sh` fills in, lets
  launchd start no other executable as root. A build signed ad hoc has no team, so it carries no
  property list and offers no helper.
- The simulator host (`Contents/Helpers/Yardlet Simulator Host.app`) has no entitlement and the app no
  `disable-library-validation`: it opens Xcode's SimulatorKit and CoreSimulator at run time, which Apple
  signed. Yardlet starts it responsible for itself in macOS's privacy system, so it holds none of the
  permissions the person gave Yardlet; a helper inside Desktop, Documents or Downloads (a development
  build there) starts from a copy in the temporary folder, so macOS asks for no folder access. The
  helper never calls `AXIsProcessTrusted`, which would list it under Accessibility in Privacy & Security.
  It runs in a sandbox that `sandbox-exec` applies as it starts (`SimulatorHostSandbox`): it reads only its
  own bundle, Xcode, CoreSimulator and the simulator runtimes, writes only Metal's shader cache, reaches
  only Yardlet's surface port beyond Apple's base profile, and has no network.
- A Developer ID identity signs with a secure timestamp (Apple's timestamp server); other identities,
  such as Apple Development for local checks, sign without one unless `YARDLET_SIGNING_TIMESTAMP=1`.
  Only a Developer ID build can be notarized.
- `YARDLET_PROVISIONING_PROFILE=<path>` embeds a Developer ID profile in the browser host
  (`Yardlet Browser Host.app/Contents/embedded.provisionprofile`) with the entitlements it grants. The
  profile must be for the App ID `<team>.com.zzunkie.yardlet.browser-host`; the app itself needs none.
  Touch ID passkeys stay off with the stock CEF build, whose keychain group has no team ID;
  `YARDLET_PATCH_CEF_WEBAUTHN_GROUP=1` gives it the signing team's (docs/BROWSER_HOST.md §7). Releases
  carry both: `release.sh` requires the profile.
- A Developer ID build keeps the browser's cookie key in the login keychain instead of the mock
  keychain, so sites in the built-in browser need signing in again once after the switch.
- Once the installed app is Developer ID signed, `stage-update.sh` and Install Update… accept only a
  build that meets its designated requirement (same identifier, same team). Build updates with the
  same identity.
- `sign-app.sh` signs Sparkle's framework from the inside out with the same identity, hardened
  runtime and timestamp (its XPC services, `Autoupdate`, `Updater.app`, then the framework), as
  Sparkle documents for Developer ID; the notarization check covers them like every other Mach-O.

### Releases

`scripts/release.sh` prepares a release and publishes nothing:

```bash
YARDLET_SIGNING_IDENTITY="Developer ID Application: <name> (<team>)" ./scripts/release.sh \
  --appcast <yardlet-site checkout>/appcast.xml \
  --appcast-x86_64 <yardlet-site checkout>/appcast-x86_64.xml --notes notes.md
```

It makes the release twice, for Apple silicon and for Intel Macs. Each time it builds the release
bundle of that one architecture with its CEF build, Sparkle's feed for it (`YARDLET_SPARKLE_FEED_URL`,
default `https://yardlet.app/appcast.xml`, and the same address with `-x86_64` before `.xml` for Intel)
and the public key, notarizes the app and its disk image with `notarize.sh` (`Yardlet-<version>.dmg`,
and `Yardlet-<version>-x86_64.dmg` for Intel), and runs Sparkle's `generate_appcast`, which signs the
image with the EdDSA key and writes that architecture's appcast with the download under the GitHub
release `v<version>`.

It then checks that every executable in each image matches its architecture, that the
browser host holds the profile and Touch ID's keychain groups, and that the key built into the app
accepts the signature, before printing the publishing steps: the GitHub release with both images as a
draft; the "Check a release's disk images" workflow (`.github/workflows/release-check.yml`), in which
macOS 15 and 26 open the draft's images and start the app and its browser host; publishing the draft
once that passes; both appcasts on the site; and the Homebrew cask's two hashes. Everything lands in
`.build/release-<version>/arm64/` and `.build/release-<version>/x86_64/`.

- Raise `CFBundleShortVersionString` and `CFBundleVersion` in `Packaging/Info.plist` and commit
  first: Sparkle orders updates by `CFBundleVersion`.
- Every release also carries the Linux host built from its commit and the files of the latest Windows
  release, and none is marked as a pre-release
  ([docs/PLATFORM_PORTABILITY.md](docs/PLATFORM_PORTABILITY.md#installing-and-updating-the-windows-app)).
- Run the performance bench on that commit first; no budget may fail
  ([docs/PERFORMANCE_BENCH.md](docs/PERFORMANCE_BENCH.md), "Before a release").
- The EdDSA key, once per maintainer: `.build/artifacts/sparkle/Sparkle/bin/generate_keys --account yardlet`
  makes the private key in the login keychain and prints the public key, which `release.sh` reads back
  with `generate_keys --account yardlet -p` (or set `YARDLET_SPARKLE_PUBLIC_KEY`; another account name
  goes in `YARDLET_SPARKLE_ACCOUNT`). Export one copy with `generate_keys --account yardlet -x <file>`
  and keep it offline, never in the repository. Without the key, installed
  copies take an update only through Sparkle's key rotation: a new key, and the same Developer ID.
- `build-app.sh` writes `SUFeedURL` and `SUPublicEDKey` only when both `YARDLET_SPARKLE_FEED_URL`
  and `YARDLET_SPARKLE_PUBLIC_KEY` are set; QA copies made by `prepare-qa.sh` drop them.
- `--skip-notarize` tries the steps locally with an image that must not be published, and
  `--ed-key-file <file>` signs with a key file instead of the keychain.

For Touch ID QA, register the explicit App ID `com.zzunkie.yardlet.browser-host` under the signing
team and create its **Developer ID** provisioning profile using the existing Developer ID
Application certificate. Store the downloaded profile outside the checkout, for example under
`~/Library/Developer/Yardlet/`; never commit it. Its team and
`com.apple.application-identifier` must match the signing identity and host, its expiration must
be in the future, and `ProvisionsAllDevices` must be true. The profile must grant the keychain
groups used by the patched CEF build (`<team>.com.zzunkie.webauthn` and `…webauthn-uvk`, usually
through `<team>.*`). The current Developer portal has no separate Keychain Sharing checkbox;
verify the generated profile rather than enabling unrelated capabilities. See Apple's [keychain sharing documentation](https://developer.apple.com/documentation/xcode/configuring-keychain-sharing).

Build in a separate worktree, then prepare a QA copy with the same signing variables:

```bash
export YARDLET_SIGNING_IDENTITY="Developer ID Application: <name> (<team>)"
export YARDLET_PROVISIONING_PROFILE="$HOME/Library/Developer/Yardlet/Yardlet_Browser_Host_Developer_ID.provisionprofile"
export YARDLET_PATCH_CEF_WEBAUTHN_GROUP=1
nice -n 10 ./scripts/build-app.sh debug
nice -n 10 ./scripts/browser-host-qa/prepare-qa.sh .build/Yardlet.app \
  .build/browser-host-qa/YardletPasskeyQA.app com.zzunkie.yardletqa.passkey
./scripts/browser-host-qa/qa-launch.sh .build/browser-host-qa/YardletPasskeyQA.app \
  "$PWD/.build/browser-host-qa/qa-home" "$PWD/.build/browser-host-qa/app.log" -- \
  --ui-fixture=conversation --ui-fixture-surface=browser --ui-fixture-browser-ignore-occlusion
```

When a profile is supplied, `prepare-qa.sh` preserves the browser host's original App ID so the
profile remains valid; the outer app and helpers still use QA identifiers. Launch through
`qa-launch.sh` with a separate QA home and the conversation fixture. The cookie keychain stays
mocked, but Touch ID QA uses the real keychain access groups and requires the person to authenticate.
On a public test site such as `webauthn.io`, confirm both registration and authentication with the
platform authenticator. A valid signature or an available authenticator alone does not establish
that either ceremony succeeded.
This does not enable iCloud Keychain passkeys (docs/BROWSER_HOST.md §7).

Runtime paths are selected per session and the local index is restored without eagerly starting either harness.

Yardlet-owned task metadata, drafts, and reading caches live under `~/.yardlet`.
New tasks use each harness's original session store. Codex runs against the native
`CODEX_HOME` (normally `~/.codex`), so the same provider session ID can be resumed
from Yardlet or the original Codex client. The Account Center uses that same home;
Yardlet does not copy credentials, settings, or session history into another home.

Previously created isolated Codex tasks retain their saved scope and continue to
resume and fork under `~/.yardlet/harnesses/codex/home`. They are not moved or silently
rebound to a different session. Native history imports retain their original IDs;
Yardlet's sidebar index and local UI state remain separate from provider storage.
See [native session storage](docs/NATIVE_SESSION_STORAGE.md) for what each task
stores and what Yardlet reads.

Additional provider accounts can be registered in Settings › Harness Accounts.
Choose an account for a new task by its available quota; saved tasks retain their selected CLI
environment.
See [provider connections](docs/PROVIDER_CONNECTIONS.md) for the supported boundaries.

Claude uses the selected official CLI's own authentication. If `claude auth status`
reports `loggedIn: false`, run `claude auth login`; the client does not import Claude
Desktop credentials or provider tokens. When no explicit Claude runtime has been saved,
the client prefers the newest executable CLI bundled with Claude Desktop before an older
PATH binary; the exact path remains visible and selectable in the new-session sheet.
