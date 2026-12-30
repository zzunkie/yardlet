# Windows

What the Windows app is built from besides its sources in `Sources/NativeHarnessClient/WinUI/` and
`Sources/NativeHarnessClient/Platform/Windows/`. How the app works is in
[PLATFORM_PORTABILITY](../docs/PLATFORM_PORTABILITY.md#the-windows-app), and what it does for the person who uses it in
[WINDOWS_APP](../docs/WINDOWS_APP.md).

| Path | What it is |
| --- | --- |
| `Bindings/projections.json` | The WinUI types the app uses, and the Microsoft packages, with their SHA-512 hashes, their bindings are generated from |
| `Bindings/swift-winrt.json`, `Bindings/swift-winrt-patches/` | The swift-winrt commit that generates the bindings, and the fixes applied on it until swift-winrt has them |
| `Bindings/Package.swift`, `Bindings/Sources/` | The bindings as Swift modules linked into the app, the bootstrapper's link, and `XamlApplication`, the application type the app derives from |
| `scripts/generate-bindings.ps1` | Builds swift-winrt, restores the packages and generates the bindings into `Bindings/Generated/`, which git ignores |
| `scripts/place-bootstrapper.ps1` | Puts the Windows App SDK's bootstrapper beside the app's executable, and the Windows App Runtime's x64 packages the app puts in place in `WindowsAppRuntime` |
| `scripts/test-swift-winrt.ps1` | Builds swift-winrt with the patches and runs its own tests, as its CI does (`.github/workflows/swift-winrt-tests.yml`) |
| `scripts/check-window.ps1` | Opens a build, measures its memory, idle processor time and what it loads, types Korean into its composer through the Microsoft Korean IME, and checks that Shift+Enter starts a new line |
| `scripts/check-browser.ps1` | Opens pages of its own in a build's browser, with the window off screen, uses them as a person and as an agent would, and checks what comes back |
| `scripts/tray.ps1` | Finds and presses a build's notification area icon for the checks |
| `scripts/start-remote-host.ps1`, `scripts/check-remote.ps1` | Start the relay and, when given one, the fixture host on it, and pair a build with that host, open a task, send a message and wait for the answer to stream in |
| `scripts/place-relay.ps1` | Puts the relay a build carries beside its executable, from `YARDLET_RELAY_URL` or Packaging/RelayURL, as `scripts/build-app.sh` puts the Mac's in Info.plist |
| `scripts/place-sign-ins.ps1` | Puts the client IDs a build signs in to services with beside its executable: GitHub's from Packaging/Info.plist, and Google's and Microsoft's from `YARDLET_GOOGLE_CLIENT_ID` and `YARDLET_MICROSOFT_CLIENT_ID` or Packaging's files outside git, as `scripts/build-app.sh` puts them in the Mac's Info.plist |
| `scripts/check-remote-host.ps1` | Turns on Settings › Remote in a build, pairs the fixture as a phone over the build's direct listener and as another through the relay with the links it copies, has each phone's message answered, checks that the listener refuses a browser's handshake and a text frame, and checks the device list and that turning the remote off closes the listener and the relay room |
| `scripts/check-local.ps1` | Starts a task in a build with the stand-in harness `check-harness.ps1` installed, allows its request, waits for its answer, and opens the build again to find the answer kept |
| `scripts/check-import.ps1` | Imports a conversation the stand-in saved for a folder chosen in Windows' folder dialog through Import conversation, checks that the stand-in was asked for the folder as Windows writes it, and finds the conversation drawn with its task's row chosen |
| `scripts/check-harness.ps1`, `scripts/fake-harness/` | Install a stand-in ACP harness with npm, let a build find it, start it through npm's shim and stop it, and check that a process the stand-in started ended with it |
| `scripts/check-codex.ps1` | Installs the Codex CLI with npm, lets a build start its App Server in the environment a task gives it, and checks that the build named Codex's home as Windows writes it, made it where Codex never ran, and had `initialize` and `thread/list` answered without a sign-in |
| `scripts/pack.ps1`, `scripts/set-app-icon.ps1`, `app.manifest` | Pack a build with Velopack into the per-user installer, the portable zip and the update feed, with Yardlet's icon and the manifest set into the executable, Velopack's library and the feed beside it, signed when given a certificate's signtool arguments or a signing command; it packs a build folder or the app a run gathered, on a computer without Swift (docs/PLATFORM_PORTABILITY.md, "Installing and updating the Windows app") |
| `scripts/check-install.ps1` | Takes the Windows App Runtime's packages from the runner's user, packs a build as two versions, installs the first without a window, updates it from a feed in a folder to the second, signed with a certificate made for the check, and removes it, checking that the install hook put the runtime in place, the hooks, the icon, the shortcut, the Apps entry and that the app's data stays as it was |
| `scripts/install-swift.ps1`, `scripts/install-windows-app-runtime.ps1`, `scripts/report.ps1` | The CI runner's Swift and Windows App Runtime, and a run's annotations |

## Building and testing

The app builds on Windows (x64) only, with [Swift](https://www.swift.org/install/windows/) 6.4.1, the version CI uses,
and Visual Studio's C++ tools, its C++ CMake tools for Windows (CMake and Ninja) and a Windows SDK. Some paths are long,
so clone with `git config --global core.longpaths true`. From the repository's folder, in PowerShell 7:

```powershell
Windows/scripts/generate-bindings.ps1
swift build --product NativeHarnessClient --force-resolved-versions
swift build --product yardlet-mcp --force-resolved-versions
Windows/scripts/place-bootstrapper.ps1 -Binaries (swift build --show-bin-path)
```

The first line makes the WinUI bindings and is needed again only when `Bindings/` changes. `yardlet-mcp.exe` beside
the app gives its tasks Yardlet's tools. The app is then `NativeHarnessClient.exe` in the folder `swift build
--show-bin-path` names. A build run from there uses the same data as an installed Yardlet ([where it keeps
data](../docs/WINDOWS_APP.md#where-it-keeps-data)), so while one of the two is open, starting the other brings the
open one forward. Another `LOCALAPPDATA` gives a build data of its own, but the harnesses' own folders,
`%USERPROFILE%\.yardlet` and the remote's keys in Credential Manager stay shared.

The Windows layer's tests (`Tests/YardletWindowsTests/`) are a build of their own:

```powershell
$env:YARDLET_WINDOWS_TESTS = '1'
swift build --build-tests --force-resolved-versions
Windows/scripts/place-bootstrapper.ps1 -Binaries (swift build --show-bin-path)
swift test --skip-build --force-resolved-versions
Remove-Item Env:YARDLET_WINDOWS_TESTS
```

With the variable still set, the app would be linked without its own linker settings.

`windows-engine.yml` builds the app and runs these tests for every pull request that changes what they are built from,
not the Mac's layers or documents, and `windows-app.yml` makes a release build, opens it, and packs, installs, updates
and removes it. The `check-*.ps1`
scripts are written for a CI runner: most of them open windows, type or change the user's settings, so do not run them
on a computer in use. An installer comes from `Windows/scripts/pack.ps1 -Binaries <folder> -OutDirectory <folder>`,
which also needs the .NET SDK ("[Installing and updating the Windows
app](../docs/PLATFORM_PORTABILITY.md#installing-and-updating-the-windows-app)").
