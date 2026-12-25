# Yardlet for iPhone

The phone remote for iOS: it follows the tasks Yardlet runs on your Mac and answers them from the phone, over the
remote protocol ([docs/REMOTE_PROTOCOL.md](../../docs/REMOTE_PROTOCOL.md)). The Mac keeps every agent, sign-in and
session; the phone lists the tasks with the sidebar's marks, reads a task's conversation as it streams (in full detail
from a Mac that sends it: the pictures sent and made, a running command's output, what a line holds, a subagent's card
with its conversation and Stop, and the phone's own words for compactions, provider notices and limits), sends
messages (into a running turn or queued after it), answers approvals, questions, plan reviews, MCP forms and browser
handoffs with the Mac card's own choices, sees and uses a task's browser tabs (taps, scrolling, typing, a site's
permission prompt), stops a turn, starts a task with the Mac's choices, starts a task the agent
suggests as offered or with its Options, changes a task's model, effort and permission mode, runs the slash commands
the Mac lets another device run, edits the message that opened a turn or forks from it, answers the questions a
Codex turn ended on or implements its plan, and pins or archives tasks. It shows what the Mac's window shows above a
task's composer (the task's notices, a paused queue), offers a turn's next steps (Try Again, Resume after a limit) and
a queued message's actions, words the Mac's refusals by their reason, and answers another device's connection
request. Choices the Mac asks to confirm before an agent may act without asking (Bypass permissions, Full access) are
asked about in the Mac's words before they are sent, and the Mac takes them only from a phone with its Terminal
permission. It opens what a task made and the files and tasks an answer links, with QuickLook and the share
sheet, and lists the Mac's scheduled tasks to run, pause or resume them. It notifies you while it is closed.

It is a SwiftUI app for iOS 17 and later. It builds `YardletRemote`, the package target the Mac's own remote is
built from, so the protocol's types, the Noise channel, pairing links, the race between the same network, Tailscale
and the relay, and the store of a conversation's items are the Mac's code, not a second copy. What its screens make of
them (the task list's sections, an approval's answers, the choices it asks to confirm, what the Mail and Calendar tabs
say before they can show anything) is in `YardletMobileCore`, which comes with the same package product and which
`swift test` checks on a Mac against the phone apps' contract (`mobile-contract/README.md`).

## Build and run

Building needs Xcode 27.1 or later. Open `Apps/iOS/Yardlet.xcodeproj`, or from the repository root:

```bash
xcodebuild -project Apps/iOS/Yardlet.xcodeproj -scheme Yardlet \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

The project uses the repository's package by its path and the versions in the root `Package.resolved`; its own
copy in `Yardlet.xcodeproj/project.xcworkspace` keeps the same pins. CI builds it, after
`scripts/check-mobile-parity.py`, when the app, `YardletRemote`, `YardletMobileCore` or the contract changes
(`.github/workflows/ios.yml`).

**Without a Mac:** "Try Without a Mac" on the first screen serves the fixture Mac (docs/REMOTE_PROTOCOL.md §17) inside
the app on loopback and connects to it through the same pairing, handshake and screens as a real Mac. Nothing leaves
the phone, and nothing of it is kept.

**With the fixture on this Mac:** the Simulator shares the Mac's loopback, so the fixture server reaches it directly:

```bash
swift run --build-system native yardlet-remote-fixture
```

Paste the pairing URL it prints into "Paste a Pairing Link", or open it in the Simulator with
`xcrun simctl openurl booted '<pairing URL>'`.

**Against a local relay:** a debug build takes `-relayURL <base URL>` in place of the built-in relay, for sign-in and
the account's Macs, for example `-relayURL http://127.0.0.1:8787` with `relay/` under `wrangler dev` (relay/README.md)
and the fixture started with `--relay ws://127.0.0.1:8787 --approve-links`, which allows a link request three seconds
after it shows it.

**Screens without touching them:** a debug build reads launch arguments for screenshots and checks: `-demo YES` starts
the demo (without asking for notification permission, as "Try Without a Mac" does), `-openTask <task ID>` opens a
task, and `-sheet newTask`, `-sheet settings` or `-sheet taskSettings` opens that sheet (`-sheet suggestionOptions`
opens the Options of a suggested task, `-sheet outputs` its Outputs and `-sheet browser` its browser tab in the open
task, `-sheet schedules` the scheduled tasks), and
`-openLink '<pairing link>'` opens a link as another app would, for example:

```bash
xcrun simctl launch booted com.zzunkie.yardlet.remote -demo YES -openTask 0F1E0001-0000-4000-8000-000000000001
```

## Layout

| folder | |
|---|---|
| `Yardlet/` | the app: `Model/` (the paired Macs, one Mac's session, a conversation, discovery, the demo Mac, App Lock) and `Views/` |
| `NotificationService/` | the Notification Service Extension that opens a push |
| `Shared/` | what both targets use: the Keychain and how a push becomes a notification |
| `Config/` | Info.plist additions and entitlements |

## Connections and storage

- A Mac is paired by its QR code (the camera) or its link, pasted or opened from another app; a link from outside
  the app is confirmed first.
- Or through the Yardlet account (docs/REMOTE_PROTOCOL.md §14.4 and §12.1): "Sign in with GitHub" and "Sign in with
  Google" sit beside Scan QR Code on the first screen and under Settings › Pair a Mac, one for each provider the relay
  lists, and none when it lists none or does not answer. Sign-in runs in `ASWebAuthenticationSession` with PKCE and
  lists the account's Macs; picking one asks it to let this phone in, and both show the same six digits until the Mac,
  or a device already paired with it, allows it. The Mac is then saved as a QR code saves it. The account's token is in
  the Keychain on this device only; Settings › Yardlet Account names the account and signs it out or, once confirmed,
  deletes it from the relay (§14.4). Both leave the Macs paired through it paired, with their notifications. A deletion
  the relay did not take keeps the sign-in and says so; one it answers with `unauthorized` ends the sign-in here too.
  A Mac linked again keeps the relay's alternate address, and every connection takes the one the Mac names. The relay
  is `YardletRelayURL` in `Config/Yardlet-Info.plist`.
- Settings › Appearance follows the system or keeps the app light or dark, on this phone only. It is set on the app's
  windows, App Lock's included, rather than with `preferredColorScheme`: a sheet already open does not go back to the
  system's appearance when that becomes `nil`.
- The phone's key for each Mac is in the Keychain, on this device only and never in a backup; the list of Macs
  (their public keys, addresses and relay room) is in Application Support, also left out of backups.
- Only the Mac on screen is connected, and only while the app is in front or a notification's Deny or Reply is being
  answered: iOS suspends an app in the background, and the Mac pushes to a phone only while it holds no connection
  from it.
- The same network is found with Bonjour (`_yardlet._tcp`, which asks for Local Network access once), next to the
  addresses the Mac named and the relay. `NSAllowsLocalNetworking` and the `ts.net` exception let the WebSocket reach
  a Mac's direct address without TLS; the Noise handshake authenticates the Mac by its key on every path.
- Words written to a task (no pictures or files) go through a queue kept on the phone, one file per Mac in
  Application Support (`remote/outbox/`, never backed up), sealed with AES-GCM under a key kept in the Keychain on
  this device only. The conversation shows each one at its end as waiting, sending, written over 12 hours ago, unsure
  or not sent, with Edit, Copy, Remove and, where it fits, Send Now or Retry. The queue sends when a message is
  written, when the Mac's snapshot comes, when the app comes to the front and while a notification's Reply is answered;
  nothing else runs in the background. Each
  message carries a `clientMessageId` (docs/REMOTE_PROTOCOL.md, `sendMessage`): one that went without an answer goes
  again with the same ID only to a Mac whose snapshot says `clientMessageIds`, and to an older Mac it waits as unsure
  for the person. One written over 12 hours ago asks before it goes, one the Mac refused stays as not sent, and a
  Mac's queue is deleted when the Mac is removed or revokes this phone. `PhoneModel.submitMessage` is the one way in,
  for the composer and for anything else that sends words to a task.
- A file opened from a Mac (§15.22) is read in parts into Caches (`mac-files/<Mac>/`, never backed up) and kept only
  while QuickLook shows it: it goes when the viewer closes, a Mac's files when that Mac is removed or the demo ends,
  and all of them when the app starts. QuickLook draws HTML without its scripts or anything from the network.

## Notifications

The Mac seals each push for this phone with the push key it made when the phone registered (§15.6, §16). On every
connection to a Mac on the app's own relay (`YardletRelayURL`), the app binds its APNs token to the Mac's room there
and registers the target the relay answers, or sends in a background push the app takes only while it registers there
(§14.5), with `provider` `apns` (TestFlight and App Store builds) or `apns-sandbox` (a build signed for development,
read from its provisioning profile); the Mac never holds the token, and the app sends it to no other relay. Removing the Mac, or the Mac removing
the phone, ends the target on the relay, and a removal the relay did not take is tried again when the app next comes
to the front. The app keeps the push key in the Keychain group it shares with the extension. The relay sends an urgent push as an alert with `mutable-content`; the extension opens it with the key its
`k` names and shows the task, what waits and the Mac's name, or keeps the app's own fallback words when it cannot.
A push that only withdraws a notice is a background push the app reads to remove that task's notifications. The relay
needs the APNs key to send any of this (relay/README.md).

An ordinary approval's notification offers Allow Once. It opens the app once the phone is unlocked and sends nothing
until App Lock is open too; the app then reads the task's page again on a live connection to that Mac and allows only
the same request, still pending, with a command short enough to allow unread (whole, one line, at most 120
characters). Anything else opens the task's card instead.

The same notification also offers Deny and Reply, and a finished or failed task's offers Reply; a question's, a
browser tab's or a code's, an approval the phone cannot answer by its request ID, and the demo's offer neither. Every
button asks for the phone to be unlocked first (`.authenticationRequired`). What the lock screen shows follows the
phone's Show Previews setting: where previews are hidden, a notification shows only its kind ("Approval requested",
"Reply") in place of the task and its words. With App Lock off or already open, Deny and Reply are answered without opening the app (`MobileNoticeActionHandler`): the app connects to
the Mac on screen for at most 15 seconds, inside the time iOS gives a notification's action. A reply goes through the
queue above with its `clientMessageId`; one the Mac took clears the notification, one that did not go in time stays
queued and the notification says it waits, and one the Mac refused says so and opens the task. A reply to another
paired Mac goes straight to that Mac's queue without connecting, and waits until that Mac is on screen. A denial is
never queued: one the Mac took, or a request no longer waiting, clears the notification, and anything else, including
a denial for a Mac not on screen, turns it into one that opens the request's card. A Mac no longer paired clears the
notification and answers nothing. With App Lock locked, the buttons open the app and a denial goes once it is
unlocked, as Allow Once does. A reply is held on the phone, sealed as the queue is (`remote/held/`, never backed up),
and a notification says it goes once App Lock is open; the notification carries no words. A reply the phone could
not keep says it was not sent instead. Whenever the app is in
front and unlocked with that Mac on screen, however it was opened, the held replies are taken off the phone first and
then go into the queue at once, written there before anything else waits, so each goes once; removing the Mac or the Mac removing the phone deletes them. The buttons
are registered again whenever App Lock is turned on or off, and an answer that arrives in the background while App
Lock is locked is still held for it. If iOS ends the background time early, the answer stops, the connection it held
is closed and no late notification follows. The app icon's badge counts the tasks with a notification in
Notification Center: the extension sets it for each push, and the app lowers it when a notification is withdrawn, its
task is read, or the list shows the task no longer waiting or unread. The demo shows one approval notification a few
seconds after the person leaves the app, scheduled on the phone; it asks for notification permission when it starts and
registers no push.

## Signing

The project signs automatically with the team that `Apps/iOS/Signing.local.xcconfig` names (`DEVELOPMENT_TEAM = …`;
git ignores the file, see `Signing.xcconfig`). The app is `com.zzunkie.yardlet.remote` with
Push Notifications and the Keychain group `com.zzunkie.yardlet.remote`; the extension is
`com.zzunkie.yardlet.remote.NotificationService` with the same Keychain group. An unsigned Simulator build runs
without either: it keeps its keys in its own Keychain group and gets no pushes.
