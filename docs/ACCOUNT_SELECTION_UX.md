# Account selection UX

The baseline is **a flow where the user sees the accounts already signed in and picks the account for the task about to
start**. The harness keeps ownership of authentication and storage. Different CLI sign-ins are not merged because they
share an email or a provider.

## Decisions

- Accounts are managed in the **Harness Accounts** section of Settings, which the sidebar's account menu also opens.
  Existing sign-ins and additional accounts show in the same list. No registration file or credential is copied
  to show an existing sign-in.
- The **Harnesses** section of Settings covers install state and executable settings. Whether an account is signed in
  does not decide whether a harness is installed. The account list can be narrowed with a harness filter and search. At
  first only harnesses **In use** show (harnesses that have tasks or saved accounts, that an agent ran a subagent on
  with `run_agent` in the last 30 days, or that were chosen for new tasks, or all of them if there are none).
  Below the search field, choose **All** or select a harness by its logo. For the subagents, Yardlet keeps one preference,
  `Yardlet.subagentHarnessUse`, with each harness's name and the time of its last subagent and nothing else; an entry
  older than 30 days is dropped when a subagent starts or Yardlet launches, and the preference goes once none is left.
  Yardlet's own evaluation judges are not counted.
- As soon as the list opens, each account shows its last looked-up values (account, plan, limits) and "Updated N min.
  ago", and Yardlet looks them up again in the background and updates each one as its answer arrives. A signed-out
  account shows as signed out, and a lookup that could not finish shows "Couldn't refresh · updated N min. ago". Every
  harness uses the same rows, limits and wording.
- In a Claude Code or Codex task, **Choose account…** opens the account sheet from the task title menu or the sidebar row's
  context menu. Both menus offer it in a remote Mac window when the host supports task actions.
  The same choices appear in the session rail under **Settings › Account**. Claude accounts need shared
  history. For a saved native Codex thread, choosing a different signed-in home copies the conversation
  there and resumes the same thread. Choosing the default login again brings the latest copy back. The
  previous home retains its copy. A pending choice can be cancelled while the current turn finishes.
- There is one account list (`AccountList`), and it shows in four places with the same rows, update wording and
  refresh position: the popover of the new task's account chip (that harness's default sign-in and
  saved accounts), a task's **Choose account** sheet (eligible accounts, most remaining limit
  first), the limit card's **Continue with another account** popover (the same list) and Settings › Harness Accounts (harness
  filter and search, grouped by account). Where an account is chosen for a task, its limits are bars with their reset
  times. Settings › Harness Accounts is about the accounts themselves (sign-in, which account new tasks use, adding and
  removing), so it says the limits on one line in the menus' words ("5h 72% remaining · Weekly 41% remaining", a
  window at 20% remaining or less in orange) with when those windows reset under it ("Resets 5h 3:00 PM · Weekly Dec 4, 9:00 AM", a line each
  where the address needs the room); the bars and pace are in Settings › Usage. An account with only one connection is one row, and when several connections
  are the same account, their connection rows sit under an account header. In the list for moving a task, the current
  account is only shown, accounts that came out signed out at the last check cannot be chosen, and there is no sign-in
  button.
- Account name, harness/provider, remaining limit and reset time are compared in short rows. Long explanations, nested
  cards and repeated select buttons are cut back. Clicking the limit area shows every limit with its exact reset time
  and the last lookup time. When there are more items than the row shows, it says +N so nothing is hidden.
- The account is chosen next to the project and harness in the new task composer. The picker shows the default
  connection and additional accounts together, and **Add another account** and **Manage accounts** open directly for
  that harness.
- Adding an account keeps the harness context and leads into sign-in. When no harness has been chosen, select it
  by logo and name from the installed harnesses that support separate account folders. The account name and folder
  choice are advanced settings. An account added without a name is saved under its harness's name and never shows a
  number. Rows name an account by the address it signed in to, with its organization after it ("jordan@example.com (Example Team)", or
  "(Personal)" for the address's own), and its harness and plan on the line under it. A saved account and a default
  login keep the address and organization they last signed in to after a sign-out, an expired sign-in or a missing
  folder, and signing in again fills in that address; a Claude Code login Yardlet never read signed in takes them from
  its `.claude.json`, which holds no credential. Until an account says which account it is, it reads as its harness
  and its folder.
  A name the person gave stays, and earlier versions' numbered names ("Claude Code account 6") read as the address.
  When several connections are one account, the account header names the harness ("Claude Code · Claude Max plan")
  when they all belong to one harness, followed by the provider when it is not that harness's own ("OpenCode ·
  Anthropic"), and names only the provider ("Anthropic") when different harnesses share the account. Each
  connection row under it is titled by its harness or the name the person gave it, and says the address on the line
  under it. When two rows would read the same, the default login reads as "Claude Code · Default login" and a saved
  connection as its saved name, numbered names included ("Claude Code account 4"); the folder is named only when the
  saved names are the same too. Messages that name a saved account (removing it, moving its tasks, a task's menu) use
  the address, followed by the same saved name or folder when two connections of one account would read the same.
  Pi picks the provider first. Sign-in for each provider
  and API-key entry belong to the CLI.
- In Settings › Harness Accounts, a signed-in account's menu has **Sign In Again…**, which opens the harness's sign-in
  for the same folder, so the account keeps its conversations; Claude Code's sign-in page gets the account's address
  (`claude auth login --email`). While a Claude Code sign-in expires within ten days or has expired, the row also shows
  **Renew sign-in** under its limits. **Sign In With Another Account…** on a default login still signs out first.
- Cancelling a new sign-in flow does not change the existing default account. The new task's choice changes when **Use
  this account** is clicked after a successful sign-in, or when a sign-in opened from a task's account controls finishes
  and the sheet closes with **Done**. Files the CLI created while trying to sign in are not deleted on Yardlet's own
  judgment.
- No saved connection, provider choice needed, status unavailable and remaining limit not provided are told apart. A CLI
  can run with an environment key or an external provider's authentication even without a saved OAuth sign-in, so
  choosing is not blocked across the board. An account is not chosen when the runtime is missing or a problem with its
  account binding is confirmed.
- Claude Code, Codex and Antigravity CLI answer for every way they sign in, so a new task on a login read as signed out,
  and still so when read again at Start, stays on the new-task screen with its draft and the sign-in. Start stays on,
  since a sign-in made in Terminal is not known until that read. A check that could not finish stops nothing; the turn
  says when the CLI refuses it. A Codex thread needs no login, so an existing Codex task stops at its next turn.
- Harnesses that do not support a new account environment get no add button that would not work. The account, session ID
  and draft of existing tasks do not change with this selection UI change.

## Sending at 100% usage

When a local send would use an exhausted plan, the new-task or task composer keeps the draft and attachments.
A notice above the input names the account, says the plan has 0% remaining, gives the reset time when available
and warns that sending now could cost extra. **Switch account** is available when another usable account
has room. Claude Code requires shared history. A saved native Codex task can switch to a different signed-in
home, including the default login. Switching leaves the draft for review. With a Codex switch pending, a
normal send waits in the queue and the account that delivers it is checked then. Sending directly into
the running turn still checks the current account.

**Send anyway** submits the current draft once. The host checks the account, model and exhausted window again
at delivery. The confirmation belongs to this call alone. It is never saved, attached to a queued message,
or used by an automatic continuation. Sending normally after the reset needs no confirmation.

## Flows to check

1. A native account already signed in shows in the list without registration and can be chosen as it is.
2. Several accounts of the same harness and their short-term and long-term limits can be compared and chosen at the same
   time.
3. Add another account does not ask for the harness again, and cancelling returns to the draft being typed.
4. Opening Manage goes straight to the account list narrowed to that harness.
5. Sign-in required and limits not provided are told apart, and an account of another harness is not chosen by mistake.
6. Choosing the default connection keeps the nil binding and does not register the native store again as a new
   environment.
