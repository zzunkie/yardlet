# The Linux host

On Linux, Yardlet runs without screens: `yardlet host` keeps a computer's tasks, runs the harness CLIs installed on it,
and serves its tasks to the Mac, Windows and phone apps over the remote protocol (docs/REMOTE_PROTOCOL.md), as a Mac
does in Settings › Remote. A server, a virtual machine or a computer that stays on runs the harnesses; the person works
with them from another device. There is no Linux app with screens.

It is the engine (docs/PLATFORM_PORTABILITY.md) with `Platform/Portable/`, `Platform/Linux/` and `Platform/POSIX/`
(the file access it shares with the Mac app), built on Linux as the app target `NativeHarnessClient` and the product
`yardlet`.

## Installing

```sh
curl -fsSL https://github.com/zzunkie/yardlet/releases/latest/download/yardlet-host-install.sh | sh
yardlet host service install
yardlet host pair
```

The installer (`scripts/linux/install.sh`, carried by a release as `yardlet-host-install.sh`) installs for the person's
own account, without root: the program in `~/.local/lib/yardlet` and the command at `~/.local/bin/yardlet`. It checks
that the computer can run the host (Linux on x86_64 or aarch64, glibc 2.35 or later, libcurl and SQLite, and it names
the package to install when one is missing), downloads `yardlet-host-linux-ARCH.tar.gz` and its `.sha256` from the
latest release, checks the package against it, and puts the program in place of one installed before it in one
rename. `YARDLET_HOST_DOWNLOAD` names another place to download from.

Every release from 0.12.0 carries the installer and both packages, built from the release's own commit
(docs/PLATFORM_PORTABILITY.md, "Installing and updating the Windows app"). A build between releases is in the artifacts
of a `linux-host.yml` run (`yardlet-host-linux-x86_64` and `yardlet-host-linux-aarch64`), and
`YARDLET_HOST_DOWNLOAD=file:///path/to/that/folder sh yardlet-host-install.sh` installs from the folder they were
unpacked in.

The package (`scripts/linux/package-host.sh`) is `yardlet` with the Swift runtime linked in (`--static-swift-stdlib`),
built on Ubuntu 22.04 so it runs on that glibc or a later one, with its resources, its version (`YardletVersion`) and the
relay a public build carries (`YardletRelayURL`) beside it. It needs glibc, libcurl and SQLite from the system. The
harnesses are the person's own installs, found as below; the host installs none.

## Keeping it running

`yardlet host service install [--name NAME] [--every-address]` writes a systemd user unit,
`~/.config/systemd/user/yardlet-host.service`, that runs `yardlet host start` with those options, enables it and starts
it now; systemd starts it again at every boot and after a failure, and its output is in
`journalctl --user -u yardlet-host.service`. Stopping it ends the harnesses with the unit's processes
(`KillMode=control-group`). Without linger, systemd stops a person's services when they log out, so `install` turns
linger on when it is off (`loginctl enable-linger`) and writes in the unit that it did (`X-YardletEnabledLinger=yes`, a
key systemd ignores); where turning it on needs an administrator, it says to run `sudo loginctl enable-linger USER`.
A host already running in a terminal must be stopped first.

`yardlet host service uninstall` stops the service, disables it and removes the unit, turns linger off only when the
unit says Yardlet turned it on, and lists what stays:

- the data folder (below): the tasks, transcripts, projects and the remote's keys and paired devices;
- the program, `~/.local/lib/yardlet` and `~/.local/bin/yardlet`, which removing uninstalls the host;
- the preferences, `~/.config/yardlet.plist`;
- each harness's own sign-in and history (`~/.claude`, `~/.codex` and the like), which belong to the harness.

Nothing else is written outside these: no system file, no package and no change to the shell's profile.

## Updating

`yardlet host update` downloads the latest release's installer and runs it, as installing did: when the release's
package is the one installed (the same SHA-256, kept in `~/.local/lib/yardlet/.package-sha256`) it says the host is up
to date and changes nothing; otherwise it puts the new program in place and restarts the service when it runs. The
installer and the package come from GitHub Releases over HTTPS, the package checked against the SHA-256 the release
lists beside it. The package is not signed yet, so that check is as strong as the release's own download.

## Commands

```sh
yardlet host start [--name NAME] [--every-address]
                                   # Run the host in the foreground until it is stopped.
yardlet host status [--json]       # Show the running host: its paths, devices and harnesses.
yardlet host pair [--no-wait]      # Show a QR code and a link that pair a device with this host.
yardlet host project add FOLDER    # Make FOLDER a project that devices can start tasks in.
yardlet host project list          # List the projects.
yardlet host service install [--name NAME] [--every-address]
                                   # Run the host as a systemd user service, now and at every boot.
yardlet host service uninstall     # Stop and remove the service, and list what stays.
yardlet host update                # Install the latest release's host, as installing did.
yardlet host login [HARNESS]       # Sign in to a harness from this terminal, or list the logins.
yardlet --version
```

`yardlet host start` runs until it is stopped: SIGTERM, Control-C, or SIGHUP when its terminal closes. A stop ends
the host as quitting ends the Mac app: the turns it cuts off are written down and continue at the next start, the
remote's connections close, and the harnesses end with what they started. A second `start` for the same account
refuses while one runs (the lock is `host.lock` in the data folder, which holds the running host's process ID). The
remote is on for as long as the host runs; the host exists to be reached.

The other commands reach the running host over its control socket, `host.sock` in the data folder: the same private
socket the Yardlet MCP server reaches the Mac app on (YardletAgentTools' `UnixSocketListener`), in a folder only the
person can open, with connections from another account dropped unread. `status` exits 3 when no host runs.

`--name` is the name devices see, the computer's host name by default.

`yardlet host pair` opens a pairing for five minutes, as Settings › Remote's Pair does on a Mac, and prints its QR
code (half blocks, black on white whatever the terminal's colours) and its link; it waits until a device pairs or the
pairing ends, and Control-C closes it. Output to a file or a pipe gets the link alone, and `--no-wait` leaves the
pairing open without waiting. The Yardlet app on a phone scans the code; the Mac and Windows apps pair from the link
(Connect to a Mac, or on Windows Connect to another computer).

A device starts tasks in a project or as a chat, as it does on a Mac. A headless host has no folder picker, so
`yardlet host project add` names the folders that are projects.

A Mac connected to the host opens its Settings as it opens another Mac's (docs/REMOTE_PROTOCOL.md, `hostSettings`):
the General, Instructions and Usage sections, whose changes the host keeps, as the Mac's remote host settings do. How
the host listens, its name and its relay are its own command's options, not settings a device changes.

## What it keeps

The data folder is `$XDG_DATA_HOME/yardlet`, else `~/.local/share/yardlet`, readable by the person alone (0700):

- the task index, transcripts, drafts, projects and schedules, as the Mac keeps them in `~/.yardlet`;
- `remote/`: the paired devices (`devices.json`), the IDs of messages phones sent in the last day
  (`sent-messages.json`), the audit log (`audit.log`) and the host's remote keys
  (`identity.json`, 0600, or the marker of keys in the keyring, below), in the Mac's formats;
- `host.lock` and `host.sock`, while a host runs.

Its preferences are in `$XDG_CONFIG_HOME/yardlet.plist`, else `~/.config/yardlet.plist`, where Foundation on Linux keeps
a program's: written when the host stops, and every half minute while it runs.

## Keys

The host's remote keys (`Platform/Linux/LinuxSecretService.swift`) go in the desktop's keyring, the Secret Service
through libsecret, when the host runs in a session that has one open, and otherwise in `remote/identity.json`, which
only the person may read (0600). A headless server usually has no keyring, and a systemd service starts at boot
before any keyring is unlocked, so a host started as a service keeps new keys in the file. libsecret is loaded when
the system has it (`libsecret-1.so.0`); nothing links it.

Where the keys are does not change once they exist. A key file is read first. Keys made in the keyring leave a marker
beside it (`remote/identity.keyring`, which holds no secret), so a keyring that cannot be read yet, still locked after a
reboot, makes the host wait for it, trying again every half minute and saying so in `status`, rather than make new
keys, which would unpair every device. The file is written whole through a temporary file the owner alone may read
(`RemoteFileIdentityStore`), and a key file that others could read is narrowed to its owner before it is read.

## Signing in to the harnesses

Each harness keeps its own login, as on the Mac. No browser opens on a server, so `yardlet host login HARNESS` (the
harness's command, `claude` or `codex`, or its id) signs in from the person's terminal, through the running host,
which knows the install its tasks start and the account folder they use (`Platform/Linux/LinuxHostSignIn.swift`).
`yardlet host login` alone lists the harnesses found and how their logins read.

- **Codex** signs in with its device code through its App Server (`account/login/start` with `chatgptDeviceCode`,
  `CodexBrowserSignIn.runDeviceCode`): the command prints an address to open on any device and a code to enter there,
  and ends when Codex says the sign-in finished. A Codex whose App Server offers no device code runs
  `codex login --device-auth` in the terminal instead.
- **Every other harness** runs its own sign-in command (`HarnessAccountBroker.loginCommand`, as the Mac's Account Center
  does) in the terminal, which is handed to it until it ends. Claude Code's `claude auth login` prints an address to
  open elsewhere and takes the code pasted back.
- After a sign-in in the terminal, the host reads the login again and the command says whether it is signed in.

**Antigravity CLI** keeps its Google login in the Secret Service on Linux (through go-keyring, over D-Bus), as on the
Mac it uses the Keychain. A headless server has none by default, so before `yardlet host login agy` the computer needs
a D-Bus session for the account (`dbus-user-session`), a Secret Service (`gnome-keyring`) and that keyring unlocked in
the session the host runs in; without a D-Bus session agy keeps its login in a file instead. It does that too when it
sees an SSH connection's variables (`SSH_CONNECTION`, `SSH_CLIENT`, `SSH_TTY`), so `yardlet` drops them before it
starts anything, as the Mac app does: a sign-in from an SSH shell, and a host started from one, keep and read the login
where the service does. Yardlet sets none of this up. The host reads the login as agy's own check reports it
(`AGY_CLI_CDE_AUTH_ACTION=check`).

## Processes

Foundation's `Process` on Linux starts each child in a process group of its own (`POSIX_SPAWN_SETPGROUP`) and its
`terminate()` signals the child alone (confirmed in swift-corelibs-foundation's source), so the node and MCP servers a
harness started would outlive it. `Platform/Linux/NativeProcessTree.swift` ends a task's process as the Mac's layer
does: it reads the process table in `/proc`, ends the descendants while the process is still their parent, then every
process left in its group, which also reaches those whose parent has already ended, and last the process itself, all
with SIGKILL. A descendant that both left the group and lost its parent first (a daemon that forked twice and called
`setsid`) is not found. Foundation closes every other descriptor in a child it starts, so a harness inherits none of
the host's sockets.

## Finding the harnesses

A systemd service starts with systemd's `PATH`, without the folders the person's shell profile adds (`~/.local/bin`
for Claude Code, npm's global folder, nvm's). As the Mac app does when the Dock opens it, the host asks the person's
login shell (the account's shell in the user database, else `$SHELL`) for its `PATH` once at start
(`Runtime/LoginShellPath.swift`, `-l -i`, at most five seconds) and starts harnesses with it; `status` answers once
that first look for the harnesses is done. Started from a terminal, it keeps that terminal's `PATH`.

Codex runs commands in a sandbox of its own, which on Linux needs bubblewrap (`bwrap`, `sudo apt install bubblewrap`);
without it each Codex task starts with Codex's notice that it is missing.

## Direct paths

The host's listener (`RemoteLinuxListener` in YardletRemote) is shaped as the Windows app's `RemoteWinsockListener`:
BSD sockets served by one thread with `poll`, the WebSocket spoken by `RemoteWebSocket` with the same rules (an
opening request read up to 8 KB and answered only for a WebSocket upgrade without Origin, so a web page cannot reach
it), and every connection a `RemoteSecureConnection` that serves nothing before its Noise IK handshake with a paired
key, as on the Mac and Windows. Port 47616, or a free one when that is taken; there is no DNS-SD advertisement, and a
device reaches the host at the addresses its pairing link names.

A server often holds a public address, so by default the host listens on loopback, the same network's private IPv4
addresses (RFC 1918) and Tailscale's (100.64.0.0/10, fd7a:115c:a1e0::/48) alone, one socket for each. It follows the
interfaces through a netlink socket: a Tailscale that comes up after the host is reached at once, and a socket whose
address is gone closes. With `--every-address`, which the person chooses, it listens on every address and also names
the public ones to devices, after the private and Tailscale ones. Its sockets close when a program starts
(`SOCK_CLOEXEC`).

## The relay

Foundation on Linux opens a WebSocket through libcurl only when it was built against libcurl 7.86 or later and the
system's libcurl was built with WebSocket support (curl 8.11 turned it on by default). The toolchain the host is built
with, Ubuntu 22.04's, was built against curl 7.81, so its `URLSessionWebSocketTask` never opens one, whatever the
system's libcurl. The host's relay socket (`YardletRemote/RemoteCurlWebSocket.swift`) asks libcurl only for the
connection (`CURLOPT_CONNECT_ONLY`: TCP, TLS checked against the system's certificates, a proxy the environment names),
which every libcurl gives, and speaks RFC 6455's handshake and frames on it itself, so the relay opens on every
distribution the host runs on.

## What it does not have yet

There is no Yardlet MCP server (so no connectors or session tools), terminal panel, browser panel or
vault. A device sees no files of a task and no review of its changes: `RemoteFileReader` reads only on macOS and
Windows, so the host offers neither, and the clients leave both panels out. No command gives a paired device full
access, which Settings › Remote › Paired devices does elsewhere: each request is allowed one at a time, and settings,
accounts, unattended schedules and the modes that ask for confirmation stay refused.

## Where it is built

`.github/workflows/linux-host.yml` builds the host and its tests for x86_64 and aarch64 in swift.org's Ubuntu 22.04
image, pinned by digest, on `main` whenever anything the Linux host builds changes, and runs x86_64 plus Ubuntu 24.04
on pull requests that change the Linux host, POSIX layer, MCP/remote targets, packaging, relay or host scripts
(`linux-engine.yml` still builds the shared engine on every engine pull request). It runs the tests of
the Linux layer and of the file access it shares with the Mac (`Tests/YardletHostTests/`) in a home of their own, the keyring's in a D-Bus session with gnome-keyring,
then `scripts/linux/check-host.sh`, which starts the
host as a person would, asks its status, adds a project, checks that a second host refuses to start and that SIGTERM
ends it, and lists what it left in its home. `scripts/linux/check-remote.sh` then checks the direct path: the host
listens on loopback and the runner's private address and not on every address, a browser's handshake gets 400, the
pairing QR code reads back as its link (zbar), and the fixture's phone (`yardlet-remote-fixture --pair LINK --new-chat
kimi-code`) pairs, starts a chat on the Windows checks' stand-in harness through the host, allows its request and gets
its answer; `yardlet host login kimi` runs the stand-in's own sign-in with a code piped to it, which reaches it;
stopping the host ends the stand-in and the process it detached, and with `--every-address` the host
listens on every address.

The same workflow packs the release for both architectures as run artifacts (it makes no release and no tag) and
checks them. On an Ubuntu runner, whose systemd is real, `scripts/linux/check-install.sh` installs from a served copy
of the release, installs the service, which finds the stand-in harness on a `PATH` only the login shell's profile
sets, pairs a phone that chats with it, updates to a newer package (the service restarts on it, and a second update
says it is up to date), and uninstalls, which leaves linger on as it found it. `scripts/linux/check-distribution.sh`
runs the package in the containers of the distributions below, on the runner's network, and tries the relay with each
one's libcurl against the relay run locally (`relay/`, `wrangler dev`), as `ws://` and as `wss://` through a TLS proxy
whose certificate a CA made for the run signed (`scripts/linux/tls-proxy.py`): the host opens its room there, the
fixture host opens one too and the fixture's phone pairs through it and gets an answer, and before the system trusts
that CA the `wss://` room does not open. Neither check opens rooms on the relay the package carries. These are checks to read, not required ones.

```sh
swift build --product yardlet --force-resolved-versions
```

## Distributions

What the checks above found, for the x86_64 package built on Ubuntu 22.04. On aarch64 the host is built, tested and
checked in Ubuntu 22.04 and its package is built, but no distribution runs that package yet:

| Distribution | glibc | libcurl | The host | The relay (ws) | The relay (wss) |
| --- | --- | --- | --- | --- | --- |
| Ubuntu 22.04 | 2.35 | 7.81.0 | runs | opens | opens |
| Ubuntu 24.04 | 2.39 | 8.5.0 | runs | opens | opens |
| Ubuntu 25.10 | 2.42 | 8.14.1 | runs | opens | opens |
| Debian 12 | 2.36 | 7.88.1 | runs | opens | opens |
| Debian 13 | 2.41 | 8.14.1 | runs | opens | opens |
| Fedora 42 | 2.41 | 8.11.1 | runs | opens | opens |
| Arch Linux | 2.44 | 8.23.0 | runs | opens | opens |
| Rocky Linux 9 | 2.34 | | refused: needs glibc 2.35 | | |
