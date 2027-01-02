# Mobile contract

The iPhone app (`Apps/iOS`) and the Android app keep the same features, screens, tokens and protocol. This folder is
that contract in a form a machine checks: what each app sends and shows, what each still lacks and why, and the
cases both run their own code against. The Mac's protocol (docs/REMOTE_PROTOCOL.md) stays the source of what the wire
carries; this folder pins what the phone apps make of it.

| File | Holds |
| --- | --- |
| `manifest.json` | The screens of each app (the table below), each feature with the requests it sends and its state on each app, and the platform exceptions |
| `tokens.json` | The phone palette, status colors, metrics and Korean line breaks (docs/DESIGN_SYSTEM.md, "Mobile") |
| `widget-policy.json` | What a `show_widget` view may load and keep: its Content Security Policy, hosts, headers and storage (docs/CONVERSATION_MEDIA.md) |
| `fixtures/wire/` | Messages as the Mac writes them: a snapshot with its capabilities, a conversation in full detail, one of each request, Mail and Calendar v2, moving a task to another AI, the host's Settings with its connectors and a browser tab's keyboard |
| `fixtures/projection/` | Inputs and the answers both apps must give: the task list's sections, the Tasks tab's mark, an approval's answers, the setting choices a phone asks to confirm, what the Mail or Calendar tab says before it can show anything, how a usage limit's share left is shown, and how the record that goes to another AI reads |

## Checks

- `python3 -I scripts/check-mobile-parity.py` checks the files' shape, that `manifest.json` lists exactly the requests
  the iPhone app sends (its sources and YardletRemote's `RemoteHostConnection`), and that `YardletTheme.swift` and
  `WidgetView.swift` hold the values here. It prints the parity debt and fails on an entry without a reason. The iOS
  workflow runs it.
- `swift test --build-system native --filter MobileContract` runs the Mac's check (`MobileContractFixtureTests`: every
  wire fixture decodes with the Mac's types and encodes back with every field it had) and `YardletMobileCoreTests`: the
  phone reads every fixture, the projections give the answers in `fixtures/projection`, and the iPhone app's theme and
  widget policy are the contract's. `YardletMobileCore` is the iPhone app's own logic for those projections, Foundation
  only, linked into the app through the `YardletRemote` product, so these tests run without a simulator.
- `--android-repo <checkout>` adds the Android app: its vendored copy against its lock, the requests its `Frames.kt`
  defines, the files the screen table names, its `Theme.kt` palette and its widget CSP. A difference the manifest
  tracks as open debt is printed as a note; any other fails.

## Screens

iOS paths are under `Apps/iOS/`; Android paths under the app's package folder in `app/src/main/java/`, the one that holds `protocol/Frames.kt`. The check
keeps this table and `manifest.json`'s `screens` the same.

| Screen | iOS | Android |
| --- | --- | --- |
| `home` | `Yardlet/Views/HomeView.swift` | `ui/home/HomeScreen.kt`, `ui/home/HomeViewModel.kt` |
| `mac_sheet` | `Yardlet/Views/HomeView.swift` | `ui/home/MacSheet.kt` |
| `new_task` | `Yardlet/Views/NewTaskView.swift` | `ui/home/NewTaskSheet.kt` |
| `conversation` | `Yardlet/Views/TaskView.swift`, `Yardlet/Model/ConversationState.swift` | `ui/conversation/ConversationScreen.kt`, `ui/conversation/ConversationViewModel.kt` |
| `composer` | `Yardlet/Views/ComposerView.swift`, `Yardlet/Views/HarnessSwitchViews.swift`, `Yardlet/Views/HandoffSheet.swift` | `ui/conversation/ConversationScreen.kt` |
| `request_card` | `Yardlet/Views/RequestCard.swift` | `ui/conversation/RequestDock.kt`, `ui/conversation/FormFields.kt` |
| `full_detail` | `Yardlet/Views/FullDetail.swift` | `ui/conversation/FullDetail.kt` |
| `item_detail` | `Yardlet/Views/TaskView.swift` | `ui/conversation/ItemDetailSheet.kt` |
| `task_controls` | `Yardlet/Views/TaskControls.swift`, `Yardlet/Views/TaskSettingsView.swift` | `ui/conversation/TaskControls.kt` |
| `task_notices` | `Yardlet/Views/TaskNotices.swift` | `ui/conversation/TaskNotices.kt` |
| `next_steps` | `Yardlet/Views/NextSteps.swift`, `Yardlet/Views/TurnExtras.swift` | `ui/conversation/ConversationItems.kt` |
| `limit_accounts` | `Yardlet/Views/TurnExtras.swift` | `ui/conversation/LimitAccountsSheet.kt` |
| `suggestion_options` | `Yardlet/Views/SuggestionOptionsView.swift` | `ui/conversation/SuggestionOptionsSheet.kt` |
| `widget` | `Yardlet/Views/WidgetView.swift` | `ui/conversation/WidgetCard.kt` |
| `markdown_media` | `Yardlet/Views/MarkdownView.swift`, `Yardlet/Views/MarkdownImages.swift` | `ui/conversation/MarkdownMedia.kt` |
| `files` | `Yardlet/Views/FileViews.swift`, `Yardlet/Model/MacFiles.swift` | `ui/files/FileViewer.kt`, `ui/files/OutputsSheet.kt`, `data/MacFiles.kt` |
| `browser` | `Yardlet/Views/BrowserView.swift`, `Yardlet/Views/TabPage.swift`, `Yardlet/Model/TaskBrowser.swift` | `ui/browser/BrowserScreen.kt`, `ui/browser/BrowserViewModel.kt`, `ui/browser/TabPage.kt` |
| `host_settings` | `Yardlet/Views/HostSettingsView.swift` | `ui/host/HostSettingsScreen.kt`, `ui/host/HostSettingsViewModel.kt` |
| `connectors` | `Yardlet/Views/ConnectorsView.swift`, `Yardlet/Model/LoopbackOAuthServer.swift` | `ui/host/ConnectorsScreen.kt`, `ui/host/ConnectorsViewModel.kt`, `ui/host/LoopbackOAuthServer.kt` |
| `mail` | `Yardlet/Views/MailTabView.swift`, `Yardlet/Model/MailCalendarStore.swift` | `ui/mail/MailTabContent.kt`, `ui/mail/MailCalendarViewModel.kt` |
| `calendar` | `Yardlet/Views/CalendarTabView.swift` | `ui/mail/CalendarTabContent.kt` |
| `schedules` | `Yardlet/Views/SchedulesView.swift`, `Yardlet/Model/ScheduleList.swift` | `ui/schedules/SchedulesScreen.kt`, `ui/schedules/SchedulesViewModel.kt` |
| `pairing` | `Yardlet/Views/WelcomeView.swift`, `Yardlet/Views/PairingScanner.swift` | `ui/pairing/PairingScreen.kt`, `ui/pairing/PairingViewModel.kt` |
| `account` | `Yardlet/Views/AccountViews.swift`, `Yardlet/Model/PhoneAccount.swift` | `ui/home/MacSheet.kt`, `ui/components/DeleteAccountDialog.kt` |
| `app_lock` | `Yardlet/Model/AppLock.swift` | `lock/AppLock.kt`, `ui/lock/LockScreen.kt` |
| `theme` | `Yardlet/Views/YardletTheme.swift` | `ui/theme/Theme.kt` |
| `demo` | `Yardlet/Model/DemoMac.swift` | `demo/DemoMac.kt`, `demo/DemoSession.kt` |
| `connection` | `Yardlet/Model/HostSession.swift` | `MacSession.kt`, `connection/ConnectionManager.kt`, `data/RemoteRepository.kt` |

## Features and debt

Each feature in `manifest.json` names its `area`, the `requests` it sends (each request belongs to one feature), and
its state on each app: `shipped`, `partial`, `missing` or `not_applicable`. A feature with `parity_required` whose
states differ, or which neither app has, is parity debt: its `tracking` says what each app does and what settles it,
and the check fails when that is empty. A feature without debt has `tracking: null`, so a reason is cleared once the
debt is paid.

What each system does its own way, with the same result for the person, is a `platform_exceptions` entry, not debt:
APNs and its notification service extension against FCM or the FOSS build's foreground service,
`SFSafariViewController` with an `NWListener` loopback against `CustomTabsIntent` with a `ServerSocket`, QuickLook
against the app's own file viewer, and the like.

## Changing the contract

1. Change the app and the contract in the same pull request: a new request goes into a feature's `requests` (and a
   fixture in `fixtures/wire/requests.json`), a new color into `tokens.json` and `YardletTheme.swift`, a policy change
   into `widget-policy.json` and `WidgetView.swift`.
2. A feature one app gains first changes that app's state and gets a `tracking` reason for the other; the other app's
   change sets its state and clears the reason.
3. A protocol change on the Mac updates the wire fixture it touches; `MobileContractFixtureTests` fails while a fixture
   holds a field the Mac no longer writes.
4. Run the checks above.

## Keeping Android in step

The Android app vendors this folder rather than reading it from here:

- It copies `mobile-contract/` whole into its own repository's `mobile-contract/`, at a commit of this repository's
  `main`, and adds `contract-lock.json` beside it: `python3 -I scripts/check-mobile-parity.py --print-lock` prints it,
  the SHA-256 of every file in the folder.
- Its tests read the vendored copy: the wire fixtures through its own decoder, the projections through its own code,
  `tokens.json` against `Theme.kt`.
- A copy that differs from its lock, or a lock that differs from this contract, fails
  `check-mobile-parity.py --android-repo`. Updating is copying the folder again and printing a new lock, never editing
  the copy.
