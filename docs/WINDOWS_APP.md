# Yardlet on Windows

The Windows app runs the same agents, tasks and sessions as the Mac app. Its engine is the Mac's and its screens are
made with WinUI 3. This page is for the person who uses it: what it does, where it keeps data, its keys, and where it
differs from the Mac. How it is built is in [PLATFORM_PORTABILITY](PLATFORM_PORTABILITY.md#the-windows-app), and how
to build and test it in [Windows/README.md](../Windows/README.md#building-and-testing).

## What it does

What each feature does is in the document [FEATURES](FEATURES.md) names for it. On Windows:

- **Agents** are found in `Path` and where their Windows installers and npm put them; one installed only inside WSL is
  not. Settings › Harnesses installs a missing one, or opens the guide for OpenCode and Cursor Agent
  ([PROVIDER_CONNECTIONS](PROVIDER_CONNECTIONS.md#installing-on-windows)). They run as you. Codex can hold its commands
  back in a sandbox once that is set up; a Codex task and Settings › Harnesses › Codex offer it until it is.
  Kimi Code and Pi run their commands in the Git Bash of [Git for Windows](https://git-scm.com/downloads/win), which
  the installer and their pages in Settings say when it is missing. An agent's `git push` over SSH can't ask for the
  passphrase of a key; add the key to Windows' OpenSSH Authentication Agent with `ssh-add` first.
- **Tasks** open in tabs, split panes and more than one window, with the session rail, find, and a side panel of tabs
  for review, files, browser pages, side chat, other tasks and the terminal.
- **The terminal** runs PowerShell 7, or Windows PowerShell without it. In a task with shell mode, a command typed
  after `!` runs in PowerShell too.
- **The browser** runs on Microsoft's WebView2 Runtime. Without the runtime Yardlet has no browser and no Settings ›
  Passwords, and Settings › Browser offers to get it ([WINDOWS_BROWSER_HOST](design/WINDOWS_BROWSER_HOST.md)).
- **Passwords** saved in the browser open with Windows Hello, once each time Yardlet starts. It asks again before a
  password is shown, copied or exported, and for each sign-in that is set to ask every time. Without Windows Hello,
  Settings › Passwords stays off. Passkeys that Yardlet makes and keeps are there too ([BROWSER_VAULT_DESIGN](BROWSER_VAULT_DESIGN.md#44-on-windows)).
- **Remote:** Settings › Remote serves this computer's tasks to a phone or another computer, and connects to another
  computer's Yardlet. Windows Defender Firewall asks once whether Yardlet may take connections.
- **Mailbox and Calendar** are off until you turn them on in Settings › General.
- **Behind a proxy**, connectors with their icons, the browser's search suggestions and the pictures in a conversation go
  through the one `HTTPS_PROXY`, or else `ALL_PROXY`, names (not to the addresses in `NO_PROXY`), or else the one in
  Windows' settings. The remote goes by Windows' settings. A scheduled run waits for its agent's service to be found; where
  only the proxy finds outside names, finding the proxy that `HTTPS_PROXY` or `ALL_PROXY` names is enough.

### Notification area

Closing the last window hides it, and Yardlet keeps working from its icon in the notification area: tasks go on, and
schedules and the remote stay on. **Quit Yardlet** in the icon's menu ends it. With Settings › General › **Show in
notification area** off, closing the last window quits. Starting Yardlet again brings the open one forward. The first
time a window hides this way, a notification says so.

A task that ends or asks something counts as unseen while its window is minimized, hidden, on another virtual desktop or
wholly behind other windows, or while the PC is locked. Then Windows' notification comes and the task is marked unread
until its window can be seen again.

Windows offers no notifications to a program that runs as administrator, so Yardlet run that way shows none.

### Installing, updating and removing

Yardlet needs Windows 11 on an x64 PC. Review and worktrees need Git for Windows too. The first start can take a few
minutes on some PCs.

`YardletApp-win-Setup.exe` installs for one Windows user into `%LOCALAPPDATA%\YardletApp`, without administrator
rights. It adds a Start menu shortcut and an entry in Windows' list of installed apps.

An installed copy looks for an update when it opens and every four hours, unless Settings › General › **Automatically
check for updates** is off. It downloads an update in the background and installs it when Yardlet quits. **Restart to
update** above the account, in the account menu, in the notification area's menu and in Settings › General does it at
once, and asks first while tasks run. A new major version, such as 1.0 after 0.12, is downloaded too, but installs only
when you choose **Update to 1.0** in one of those places and confirm it. A check that fails is tried again after a quarter of an hour, up to four times.
After a week in which none worked, Settings › General says so with the reason, and it says when an update couldn't be put
in place. A copy built from source says in Settings › General that it does not update itself. A release looks for updates among this
repository's GitHub releases and checks a download against the SHA-256 listed there
([details](PLATFORM_PORTABILITY.md#installing-and-updating-the-windows-app)).

The portable copy (`YardletApp-win-Portable.zip`) updates itself the same way. Extract the whole zip into a folder of your
own that isn't synced, by OneDrive for instance, and open `Yardlet.exe` there: opened from inside the zip it lacks its
other files. When the folder was moved, open it once from its new place, and **Launch at login** leads there again.

Quit Yardlet first (**Quit Yardlet** in the notification area's menu), then remove it in Windows' Settings › Apps ›
Installed apps. That takes the app, its shortcut, its notifications,
its link and browser registrations and its **Launch at login** entry. For a portable copy turn **Launch at login** off,
then quit Yardlet and delete its folder; the entries for its links and notifications stay in the registry and do nothing.
Either way everything under [Where it keeps data](#where-it-keeps-data) stays, and so does the firewall's permission.

To take Yardlet's own data as well, delete those places after removing it, but look into `Yardlet` in your Documents
folder first: the files there are yours. Before removing it, use **Export** in Settings › Passwords to keep saved
passwords, as nothing else can open `%USERPROFILE%\.yardlet\vault`, and look into `%USERPROFILE%\.yardlet\worktrees`,
which may hold work of tasks that isn't merged yet.

### Default browser

An installed copy can be chosen in Windows' Settings › Apps › Default apps for web links and HTML files. Yardlet never
asks to be. A link then opens beside the task the front window shows, or beside New task. What Yardlet opens outside
itself goes to your default browser, and to Edge or another installed browser when that is Yardlet itself.

## Where it keeps data

| Place | What is there |
| --- | --- |
| `%LOCALAPPDATA%\Yardlet` | The task index, drafts, projects, schedules, open tabs, account limits last read, token counts and reading caches |
| `%LOCALAPPDATA%\Yardlet\transcripts` and `conversation-archive.sqlite3` beside it | The tasks' conversations, and the archive that is searched |
| `%LOCALAPPDATA%\Yardlet\preferences.plist` | Settings, with `preferences-copy.plist` beside it in case the file is cut off |
| `%LOCALAPPDATA%\Yardlet\Browser` | The browser's profiles, visited addresses and what each site may do |
| `%LOCALAPPDATA%\Yardlet\connector-credentials` | Connector sign-ins, sealed for your Windows account (DPAPI) |
| `%LOCALAPPDATA%\Yardlet\remote` | Paired devices, paired computers and the remote's audit log |
| `%LOCALAPPDATA%\Yardlet\logs` | Logs of account checks and of the tasks' turns, and `hangs.log` |
| `%USERPROFILE%\.yardlet` | Folders of accounts added in Yardlet, the connector list, Yardlet Instructions, Git worktrees made for tasks and earlier versions of updated CLIs |
| `%USERPROFILE%\.yardlet\vault` | Saved passwords, addresses and cards, sealed with a key that only Windows Hello brings back |
| `%USERPROFILE%\.yardlet\agent-runs` | What the subagents Yardlet ran for a task said and did |
| `Yardlet` in your Documents folder, also where OneDrive has moved it | The folders of chats without a project, by date |
| Credential Manager | The remote's keys and the Yardlet account's sign-in, under names that start with `com.zzunkie.yardlet.remote` |
| `%LOCALAPPDATA%\velopack\velopack_YardletApp.log` | The log of installs, updates and removal |

When Yardlet cannot make sense of one of its files, such as the settings, the drafts or a task's saved conversation, it
goes on without it (the settings from their copy) and keeps it in the same folder, with `-unreadable-` in its name. When
only some of the schedules, projects, drafts, saved sign-ins or entries of a conversation in a file make no sense, the
others stay.

Agents keep their own sign-ins and session histories in their own folders, such as `%USERPROFILE%\.claude` and
`%USERPROFILE%\.codex`. Yardlet reads them there, and removing Yardlet does not touch them.

`hangs.log` gets a line when the window did not answer for two seconds: the time, how long, and Yardlet's version.
**Show Diagnostic Logs** in the command palette (Ctrl+K) opens the folder, and **Report a Problem…** there opens a bug
report in your browser with the versions filled in. Yardlet does not send the logs. What the app does send is under
[Privacy](../README.md#privacy) in the README.

## Keyboard shortcuts

Settings › Keyboard shortcuts lists the keys and changes them. Those that can't be changed, among them the ones marked
fixed here, stand in a group of their own at the end. Keys Windows, a text box or a fixed key of the same place needs
are refused. These are the defaults:

| Window | Keys |
| --- | --- |
| New task · New Window | Ctrl+N · Ctrl+Shift+N |
| Command palette · Settings · Yardlet Help | Ctrl+K · Ctrl+, · F1 |
| Sidebar · Search tasks | Ctrl+\ or Ctrl+B · Ctrl+Shift+F |
| Previous · next task · next needing attention | Ctrl+Shift+[ · Ctrl+Shift+] · Ctrl+Alt+A |
| Pinned row 1 to 9 | Alt+1 to Alt+9 |
| Pin · mark unread · rename · archive | Ctrl+Alt+P · Ctrl+Shift+U · F2 · Ctrl+Shift+A |
| Activity view · session rail · side panel | Ctrl+Alt+U · Ctrl+Alt+I · Ctrl+Alt+B |
| Chat · Review · Terminal · Browser | Ctrl+1 · Ctrl+2 · Ctrl+3 · Ctrl+4 |
| Terminal | Ctrl+J or Ctrl+` |
| Model menu | Ctrl+Shift+M |
| New · close · reopen tab | Ctrl+T · Ctrl+W · Ctrl+Shift+T |
| Pin or unpin the shown tab | none until you choose one |
| Next · previous tab, or task while no tabs are shown | Ctrl+Tab or Ctrl+Page Down · Ctrl+Shift+Tab or Ctrl+Page Up |
| Back · forward | Alt+Left · Alt+Right |
| Split right · down | Ctrl+Shift+D · Ctrl+Alt+Shift+D |
| Focus · maximize · close pane | Ctrl+Alt+arrow · Ctrl+Alt+Enter · Ctrl+Alt+W |
| Find · next · previous result | Ctrl+F · F3 · Shift+F3 |
| Zoom in · out · actual size | Ctrl++ · Ctrl+- · Ctrl+0 |
| Save the open file | Ctrl+S (fixed) |
| Replace in the open file, with the keyboard in it | Ctrl+H (fixed) |

| Elsewhere | Keys |
| --- | --- |
| Message box: send or allow once · new line | Enter · Shift+Enter |
| Message box: send the other way (steer or queue) | Ctrl+Enter |
| Message box: bold · italic · code | Ctrl+B · Ctrl+I · Ctrl+E (fixed) |
| Terminal: copy · paste · attach the selection to the message | Ctrl+Shift+C · Ctrl+Shift+V (fixed) · Ctrl+Shift+L |
| Browser: address · reload · reload without cache | Ctrl+L or Alt+D · Ctrl+R or F5 · Ctrl+Shift+R, Ctrl+F5 or Shift+F5 |
| Browser: tab 1 to 8 · last tab | Ctrl+1 to Ctrl+8 · Ctrl+9 |
| Browser: print · developer tools | Ctrl+P · F12 or Ctrl+Shift+I |
| Mail: send | Ctrl+Enter |
| Open model list: model 1 to 9 · agent's question: option 1 to 9 | 1 to 9 · 1 to 9 |

The nearest place takes a key first: with the keyboard in a page Ctrl+T opens a browser tab, in a message box Ctrl+B
is bold, and in the terminal Ctrl with a letter goes to the shell, except Ctrl+V, which pastes, Ctrl+C while text is
selected, which copies, and the key that shows the terminal. Settings › General › **Send shortcut** can make Ctrl+Enter
send; Ctrl+Shift+Enter then sends the other way. Characters typed with AltGr are never taken as shortcuts.

## Different from the Mac on purpose

- Yardlet looks and behaves like a Windows app: Windows' own title bar buttons, window material, text fonts and accent
  color, menus and file dialogs, File Explorer and the Recycle Bin.
- The notification area stands for the menu bar, and a number on the taskbar button for the Dock badge. Notifications
  and their sounds follow Windows' own settings.
- Each main window has tabs of its own. The Mac's windows show the same tabs.
- The side panel's tabs stand below the title bar, and text in a conversation is never smaller than 12.
- Another computer's settings open as a page in its window.
- **Interface font** offers System and Serif.
- Pages open in WebView2 instead of the Chromium the Mac app carries, and only Firefox's sign-ins can be brought in
  ([BROWSER_SESSION_ISOLATION](BROWSER_SESSION_ISOLATION.md#10-importing-sign-ins-from-another-browser)).

## Only on the Mac

- Computer Use, and the iOS simulator and Android panel
- Keeping tasks working with the lid closed
- Connectors for the Mac's own calendars, reminders and contacts, and for Xcode
- MCP Code Mode, and **Send now in Antigravity tasks**
- Markdown shown styled while it is typed
