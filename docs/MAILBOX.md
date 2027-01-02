# Mailbox

The mailbox shows the inboxes of the Gmail, Outlook Mail and IMAP mail accounts connected in Settings › Connectors beside tasks, as a word under Scheduled tasks: **Mail**. Threads are
read in place, written to and answered there, and handed to an agent by name. Mail stays on the
service: the mailbox reads it when it is shown and keeps it in memory only. Only a message being written that
the service does not have yet is kept on disk (see "What is kept").

## Turning it on and off

- Settings › General › **Mailbox**, off by default. While it is off the Mail word is not shown, nothing
  is read and nothing is watched.
- Turning it off stops the watch, closes what is open (the mailbox's browser panel and its pages too), forgets
  every list, thread and search in every window, and removes the history cursors. A changed message being written
  is kept and comes back once the mailbox is on again (see "What is kept"). A window showing the mailbox goes back to
  its tasks. The mail connectors and their Keychain items stay; they belong to Settings › Connectors.
- Settings › Notifications › **New mail**, chosen for each account (Off, Favorite people only, All mail), Off by
  default and shown while the mailbox is on.

## Accounts

- For Gmail, choose Settings › Connectors › Add connector › **Mail (IMAP)** and enter a Google App Password.
  An account with an existing custom, non-agentic Google OAuth grant for the mailbox can also use the Gmail API.
  Signing in for agent tools alone does not connect the native mailbox. A Google account whose Gmail agent tools
  are connected but which the mailbox does not list shows **Show in Mail** on its row in Settings › Connectors ›
  Google: it asks only for the app password and connects over Gmail's servers whatever the address's domain, so a
  Workspace address works too. While such an account exists, the mail list's foot names it with **Add to Mail…**,
  which opens that page; a remote host's window does not show it.
- Outlook Mail uses Microsoft Graph. Mail (IMAP) accounts use IMAP for reading and SMTP for sending.
  When an account leaves the mailbox, Yardlet clears its cached mail and sync cursor.

## What is kept

- In memory: each account's folders, the first page of each inbox, the folders a window opened, the
  last 30 threads opened, and a search's results until the search is cleared.
- On disk: only, per account, where its history was last read up to: the Gmail history ID, Graph's
  inbox delta link with the time it was taken, or an IMAP inbox's UIDVALIDITY, next UID and counts
  (`Yardlet.mailboxCursors` in Yardlet's defaults), so mail that came while Yardlet was closed is told once
  it opens. Nothing else of a message that was read is written to disk, and no word of any to the log.
- Also on disk: a changed message being written, from when it is closed (by the person, by starting another one, with
  its window or the mailbox, or when its account leaves or Yardlet quits) or could not be saved or sent, until the
  service has it, it is discarded or its connector is removed. `mail.json` in Yardlet's `drafts`
  folder (`~/.yardlet/drafts` on the Mac, `%LOCALAPPDATA%\Yardlet\drafts` on Windows; only the person can read it)
  holds its recipients, subject, words with the original a reply quotes, and the paths of its files. It comes back
  when the mailbox is shown.
- Also on disk: the last five searches made with conditions (`Yardlet.mailRecentSearches`): the words and conditions
  typed, never what they found. Removing an account forgets those made in it. Whether the inbox keeps promotions and
  social mail apart is `Yardlet.mailGroupsPromotions`, on until it is turned off on the Mac. It is the
  person's choice only: the lists follow it in the next design, and the released one always keeps one inbox.
- Also on disk: the favorites (`Yardlet.mailFavorites`, `MailFavoritesStore`): at most 50 mailboxes and people in
  their order, each a mailbox's account and ID or a person's address, with the name shown. They are kept on the
  computer that holds the accounts, and another computer's window reads and changes that computer's list (below,
  "From another computer"). Removing an account forgets its mailboxes there, whether the mailbox is on or off; turning
  the mailbox off for a while forgets nothing.
- Also on disk: the senders whose images always load (`Yardlet.mailPictureSenders`, `MailPictureSendersStore`): for
  each account up to 1,000 addresses in lower case, the oldest going first. The list stays on the computer it was made
  on: a paired computer's window keeps its own for that computer's accounts and sends it nowhere. Removing an account
  or the paired computer forgets it; turning the mailbox off does not.
- Also on disk: per-account signatures (`Yardlet.mailSignatures`, `MailSignaturesStore`), one per mail account,
  omitted when blank and removed when its account is removed.
- In memory only (never written to disk): recipient autocomplete suggestions (`MailRecipientDirectory`), gathered
  from loaded threads, a lazy read of each account's recent Sent mailbox on first compose, and connected contacts.
  Cleared when an account leaves or the mailbox is turned off.
- An HTML message's content rule list is compiled into the temporary folder, not the person's Library.

## The sidebar

- The list starts with **All inboxes**, every account's inbox newest first. An account with more to read
  ends at the oldest thread read of it, and other accounts' older threads wait until it is read that far
  too, so the list has no gap in time. A row shows an unread dot, the
  senders (the account itself as "me") and the number of messages, the time (today's time, this week's
  day, else the date), the subject (after an orange **Draft** when the thread holds one), and, with
  several accounts, the account before the first words.
- **‹ Mailboxes** over the list shows the accounts and their folders in the list's place, as Mail does on
  a narrow screen: All inboxes, then for each account its Inbox, Starred, Sent, Drafts, All Mail, Spam and
  Trash in the order and with the names of Gmail's web app, then its labels by name, nested labels
  indented. Labels hidden from Gmail's label list are left out. An Outlook account lists Inbox, Sent
  Items, Drafts, Archive (when it has one), Junk Email and Deleted Items as Outlook names them in the
  account's language, then its other top-level folders under **Folders**. Each account and each
  account's labels or folders fold. Unread counts come from Gmail for the inbox and spam; Drafts shows its count.
- Choosing a folder lists it, read from Gmail when it is not an inbox (`users.threads.list` with its
  label; All Mail with no label; Spam and Trash with `includeSpamTrash`). A list reads 50 threads at a
  time; as its end comes into view the next page is read from the page token Gmail gave. Reading the
  first page again after new mail keeps the threads read further down.
- An account that can't be reached is asked again after 2 minutes, then ever later, up to 10. A paired computer's
  mailbox doesn't wait that long once the line to it is back: when a read was lost with the line, its accounts are
  asked at once, and the folder chosen last, lists that failed and a message or search that failed are read again.
- Typing in **Search mail** narrows the list at once; a pause of 0.4 seconds, or Return, asks Gmail's own
  search (Gmail's search syntax) of the account listed, or of every account for All inboxes. Older mail is
  found this way rather than kept here.

### The list in the next design

On the Mac, `NewDesign.isOn` puts `MailDesignList` in this list's place. The released list above stays as it is.

- **The title** names the mailbox shown, with the one it is nested in before it, and its unread count. Choosing it puts
  the mailboxes in the list's place (`MailFolderPanelLine`), under the same title row, which then says **Mailboxes**, and
  the favorites: All inboxes, Promotions & news, then each account, the first one open. Choosing a mailbox, the title
  again or Escape brings the list back where it was scrolled to. Starred, Archive, Spam and Trash share one line until it
  is opened, which says **More** when their names don't fit, and nested mailboxes stay folded except those around the
  mailbox shown. From 24 mailboxes on, a field at the top finds one by name.
- **A mailbox's name** takes up to two lines, and its tooltip has it whole. Mailboxes nested deeper than three steps are
  indented by three.
- **A mailbox's menu** holds what its account can do (`MailFolderAction`): favorite, and where the service manages
  mailboxes, New mailbox inside, Rename and Delete; Spam and Trash have Empty, or **Open in Gmail** where Gmail has no
  call for it. Deleting and emptying ask first with the count and what becomes of the mail. An account on a computer
  that reports no abilities offers none of these, and neither Delete, Move nor Report as spam on its mail.
- **Favorites** are a strip under the title, hidden while there are none. A chip is dragged onto another, or moved by
  its menu, to change the order. A mailbox is added from its menu; a person from the menu of the sender's name in a
  message, or the thread's More menu. A person shows the mail received from and sent to their address in every account, newest first; this is not
  kept as a recent search. Renaming a mailbox here keeps its favorite, and deleting it removes the favorite.
- **Promotions & news** takes one row over an inbox while something in it is unread, or matches the filter when one is
  on, and no row otherwise. The filter menu turns the grouping off. The lists change only once the new ones are read,
  and a change under way, its failures and its Undo go on through it ("A list read while mail changes"). Promotions that can't be read stay in the inbox,
  or keep the list already read, and the list says why.
- **The filter** narrows the list to unread, starred or with files. It reads only what is loaded, so its foot offers
  **Load more** in place of reading on by itself. The open thread stays listed until another is chosen.
- **Choosing several.** ⌘-click adds or removes one, ⇧-click takes the range, ⌘A takes every thread loaded, and
  Escape or a plain click ends it (`MailListPicks`). The reading side then shows the count and what can be done to all
  of them. Threads the service refused stay chosen, with the count and reason said at the foot.
- **A row** shows Archive, Delete and Star under the pointer. Its menu and the thread's More menu are the same one
  (`MailThreadMenu.items`). Rows are dragged onto a mailbox in the panel or the strip; holding over the title, an
  account or the one-line mailboxes opens them. A mailbox of another account refuses the drop (`MailDrop`), and Spam
  and Trash report and delete.
- **A drag** carries an ID of its own, and its window holds what is dragged under that ID (`MailDragHold`) until the
  mouse is let go. A drop takes it only when the ID it was given is the one held in the same window and the list has
  not changed since, so a cancelled drag or another window's moves nothing, and a drop with another ID leaves the one
  held as it is. Only the threads still listed are moved, from where they are now. Favorites are put in order the same
  way, unless the favorites changed since the drag began.
- **In a search or a person's mail** each thread is treated by the mailbox it is in (`MailThreadSummary.folderIDs`,
  `MailOrigins`): Archive is offered only for what is in an inbox, a move starts from where the thread is, and one
  whose mailbox isn't known is not moved, deleted or reported as spam. One the service finds already there stays listed,
  with nothing to undo.
- A change that fails comes back only to the list it was made in. Once another list, search or person is shown, neither
  the threads, the ones chosen nor the choice of the next one touch what is shown now. A search is another
  list from the moment it is asked for, the same words again too, and once more when its results arrive. The open thread
  is let go when its move from an earlier list is done, unless the list shown now has it or it was opened again since.
- When the open thread leaves the list, the next one opens, or the one before it at the end. While a message is being
  written or another page is shown, only one that was read already opens, so nothing is marked read unseen.
- **Undo** shows at the foot for the newest step's five seconds when the step took mail out of the list, naming the
  subject for one thread and the count for several. Starring or marking one thread as read shows none, as the row itself
  tells it; several at once show the count. ⌘Z takes back step after step, those too, unless text is being edited.
  Pressed while a change is under way, ⌘Z waits for the service and takes that change back.
- A mailbox that was deleted, and **Promotions & news** once the grouping is off, is left for all inboxes in every window
  that shows it; a renamed one stays shown under its new name.

On Windows the same switch puts `MailNextList` in the place of `MailListPane`, with the same shared rules. What differs:

- While the mailboxes are shown, ↑ and ↓ walk them, ← and → fold and unfold, and the star shows on the row that has the
  keyboard. Holding a drag over the title shows them too; the rows stay under them, out of sight, until the drag ends.
- Ctrl-click and ⇧-click take ⌘-click's and ⇧-click's part. With the keyboard, Ctrl+Space adds or removes a thread, and
  once several are being chosen Space does so and ⇧Space takes the range.
- Archive, Delete and Star under the pointer are one set of buttons for the whole list. The keyboard has them in the
  row's menu (the menu key or ⇧F10).
- Drags go through the window's `TaskDrag`, not through the system's drag and drop. A mailbox that refuses the mail is
  outlined in red, and Escape ends the drag before anything else hears it.
- Where the list isn't in the sidebar, as in a paired computer's window, **New message** stays beside the filter.

On Windows the reading side is the same page with Windows' own parts (`MailPane`): the count and the choices for
several threads (`MailSelectionPage`), Undo and what the service refused over the foot (`MailNotices`), and Archive,
Delete, Move and More at the top (`MailThreadToolset`). Four things differ:

- **Move to…** opens one list with a field that finds a mailbox by name (`MailMoveFlyout`), also from a menu, where the
  Mac has a menu in a menu.
- Ctrl+A selects the text while the keyboard is in a message's words, and every loaded thread elsewhere
  (`WindowsMailKey`).
- Ctrl+Z, Ctrl+P and Escape reach the mailbox from a message's page too (`PageWithOwnKeys`); a key held down acts once.
- **Print…** and **Save as PDF…** use a WebView2 page of their own ("Reading in the next design").

## Outlook

- A thread is an Outlook conversation (`conversationId`): a folder's newest messages
  (`me/mailFolders/{id}/messages`, newest first, no body) are gathered into one line per conversation,
  and opening one reads its messages in every folder (`me/messages?$filter=conversationId eq …`) with
  their HTML and files. Search is Graph's (`$search`, KQL).
- Outlook keeps read state per message, so marking a thread read or unread changes each message that
  differs; Star flags the newest message and taking it away clears every flag; Archive, Not spam and Move
  out of the Trash move the conversation's messages in the inbox, Junk Email or Deleted Items. Delete and
  Report spam move its messages outside Sent Items and Drafts to Deleted Items or Junk Email (`move` with the
  well-known name), or all of them when it has messages only there, and a move takes only those in the folder it is
  moved from. A change that finds nothing to move is done and leaves nothing to undo. Undo takes back only
  the messages that moved, each to the folder it came from (`MailMovedMessages`), so one that was in the Archive before
  the rest were archived stays there. Undo names the folders by their Graph IDs, as the folder list does. A moved message gets a new ID, so an
  open thread is read again and the Undo steps before that move take the new ID too. When Graph refuses a message after
  others of its conversation moved, the conversation counts as refused and stays listed, and an Undo step keeps what
  moved.
- A reply, reply to all or forward starts from Graph's own (`createReply`, `createReplyAll`,
  `createForward`), which threads it and carries a forward's files; what was written then replaces its
  fields, as text. Chosen files are added once each, a file from 3 MB through an upload session. A new draft
  whose words or files Graph then refuses is deleted again, so tries don't pile up in Drafts. When the line itself is
  gone, so is the way to delete it, and that one stays.
- Mailboxes are read page by page (`@odata.nextLink`) and down through every `childFolders`, each under its own parent,
  those inside Inbox, Sent Items, Drafts, Archive, Junk Email and Deleted Items too (`MailFolder.within`), at most 16
  deep (`OutlookMailTransport.deepest`). Lists indent at most six steps (`MailFolderIndent`), so a deep one's name still
  fits.
- New mail: the inbox's delta query, begun over the last day's mail and followed to its `deltaLink`,
  every minute. Unread mail that came after the link was taken, not a draft and not in the Other inbox,
  is told. A link Graph no longer knows (410) starts again.
- **Open in Outlook** opens the newest message's `webLink` in the mailbox's browser panel (see "Links"). **Ask an agent** names
  the newest message and the connector's `get_message`.

## Mail accounts over IMAP

IMAP accounts (Gmail, Naver, Daum, Kakao, NAVER WORKS, iCloud, Yahoo, AOL, Zoho,
Fastmail, Proton Mail through its Bridge, or any IMAP server) are added in Settings › Connectors › Add
connector › **Mail (IMAP)**, as Apple Mail and Thunderbird add them.

- **Adding.** The address picks the service (`MailServerPreset`): its IMAP and SMTP servers, the user name
  (iCloud's is the part before the `@`) and what the person does first on the service's website, each step
  with a link: turn on two-step verification, make an app password, and turn on IMAP where the service has
  a switch for it (Naver, Daum, Kakao, Zoho). **Create app password** below the password field opens the
  service's app password or account settings page. For Gmail it passes the entered address to Google to select the
  account, including a Workspace account. **Other IMAP server** takes the servers, ports, TLS or
  STARTTLS and the user name by hand. Outlook.com, Hotmail, Live and MSN addresses use Microsoft 365.
  **Connect** signs in to the IMAP server and to the SMTP server once and out again, reading and sending
  nothing; only then is the account added. A refused sign-in says to check the app password and the steps.

  | Service | IMAP | SMTP |
  |---|---|---|
  | Gmail | `imap.gmail.com:993` | `smtp.gmail.com:465` |
  | Naver Mail | `imap.naver.com:993` | `smtp.naver.com:465` |
  | Daum Mail | `imap.daum.net:993` | `smtp.daum.net:465` |
  | Kakao Mail | `imap.kakao.com:993` | `smtp.kakao.com:465` |
  | NAVER WORKS | `imap.worksmobile.com:993` | `smtp.worksmobile.com:465` |
  | iCloud Mail | `imap.mail.me.com:993` | `smtp.mail.me.com:587`, STARTTLS |
  | Yahoo Mail | `imap.mail.yahoo.com:993` | `smtp.mail.yahoo.com:465` |
  | AOL Mail | `imap.aol.com:993` | `smtp.aol.com:465` |
  | Zoho Mail | `imap.zoho.com:993` (`imappro` for organizations) | `smtp.zoho.com:465` (`smtppro`) |
  | Fastmail | `imap.fastmail.com:993` | `smtp.fastmail.com:465` |
  | Proton Mail Bridge | `127.0.0.1:1143`, STARTTLS | `127.0.0.1:1025`, STARTTLS |

- **What is kept.** The app password is in the Keychain under the connector, and nowhere else: not in a
  file, the log or a command. The servers and the address, which are not secret, are in the connector's
  record (`connectors.json`). Removing the connector deletes both; the app password stays valid at the
  service until the person deletes it there.
- **Connecting.** Every connection is TLS from the first byte or upgraded with STARTTLS before signing in,
  and the server's certificate is checked against its name; a server that offers neither is not used.
  The Mac connects with `URLSessionStreamTask`. Foundation on Windows has none, so there it is Windows'
  `StreamSocket`, which also refuses a revoked certificate (`WindowsMailSocket`). A read ends after two
  minutes without an answer, a write after one, and closing the socket ends both at once
  (`MailStreamCalls`). Linux has no mail connections yet.
  Each account keeps one IMAP connection for the mailbox and its agent tools (`IMAPMailSession`), checked
  with `NOOP` after two minutes unused and opened again when the server closed it. SMTP is signed in to
  for each message sent.
- **Folders.** The inbox, then the folders for sent mail, drafts, an archive, spam and the trash, found by
  the server's special-use attributes (RFC 6154) or else by the names services give them in English and
  Korean (보낸편지함, 임시보관함, 스팸편지함, 휴지통), then the person's own folders under **Folders**,
  nested ones indented. Folder names in IMAP's modified UTF-7 are read as text. Unread counts come from
  `STATUS` for the inbox and spam; Drafts shows its count.
- **Lists and threads.** IMAP has no threads, so each message is a line of its own, newest first, 50 at a
  time, with its first words from the start of its body. Opening one reads it whole up to 4 MB; a larger
  message reads only its text and HTML and lists its files. Reading uses `BODY.PEEK`, so only the
  mailbox's own read sync marks it read. A plain-text part that is itself HTML, as some senders' are, is
  read as HTML, and a subject or name sent as raw bytes that are not UTF-8 is read in the message's
  charset, else as Korean code page 949, else as Latin-1.
- **Search** is the server's (`SEARCH TEXT`, any language as UTF-8) over the inbox, the archive and sent
  mail, or over the one folder an agent gives as `folderId`, its sequence numbers read with the FETCH the
  list uses. A folder where TEXT finds nothing is searched again by subject and sender. When nothing is
  found, the server is asked to find its last message by number; a server that cannot is said to have no
  search, rather than shown as no results.
- **Changes.** Read and Star are the `\Seen` and `\Flagged` flags; Archive moves the message to the
  archive folder, made as "Archive" the first time on an account without one, as Mail and Thunderbird
  do; Not spam and Move out of the Trash move it to the inbox; Delete and Report spam move it to the trash
  or spam folder. Several messages of one folder go in one command (`UID STORE`, `UID MOVE`), 400 UIDs at most so the
  line stays within what servers take. Without
  `MOVE` a message is copied, marked `\Deleted` and removed with `UID EXPUNGE`; a server without UIDPLUS is
  asked first which messages are marked, and the folder is expunged only when they are all ones being moved.
  A message marked `\Deleted` and not yet expunged is not listed. The server's `COPYUID` gives the moved messages'
  new IDs, so they can be moved back; without it they can't.
  A move goes only to a folder the server lists as selectable. There is no **Open in** button: these
  services have no web address for one message.
- **Writing and sending.** A draft is a message saved in the account's Drafts (`APPEND`, `\Draft`), with
  its own `From`, `Date` and `Message-ID`; saving again saves a new one and deletes the one before.
  Sending reads the draft as saved, assigns a fresh `Message-ID` (replacing any on the draft so servers
  that deduplicate by `Message-ID`, such as Gmail, keep the Sent copy distinct from the draft being
  deleted), sends it over SMTP to its To, Cc and Bcc with the Bcc line left out of
  the message, keeps a copy in Sent unless the server already put one there (its `Message-ID` among the
  envelopes of Sent's newest 20 messages, or always on Gmail sending through `smtp.gmail.com`), and
  deletes the draft. Once the SMTP server took the message, the message is never sent again: the Sent
  copy and the draft's deletion run on the open connection, or on a new one when the server closed it
  meanwhile, and a failure there does not fail the send. When the draft could still not be deleted, the
  agent tool's answer says it was sent and that the draft is still in Drafts, so it is not sent twice.
  A draft is deleted with `\Deleted` and `UID EXPUNGE`; on Gmail (`X-GM-EXT-1`), where that only takes a
  label away, it is moved to the Trash and deleted there.
  A folder's UIDVALIDITY may be 0, as Naver Mail's is; message IDs carry it as given.
- **New mail.** The inbox's `STATUS` every minute (one command on the open connection): a new UIDVALIDITY
  reads the inbox again, a higher next UID reads the flags of the inbox's newest messages, no more than
  the UIDs given out since and at most 50, and those given a UID since the last check that are unread and
  not drafts are told. IMAP IDLE is not used; most services do not document it and a minute is what the
  other accounts wait.
- **Refused password.** A server that refuses the app password later marks the connector as needing the
  account again and stops the account's watch; adding the same address again replaces the password.
- **Agents** read and draft through the connector's tools (`mail_search_messages`, `mail_get_message`,
  `mail_list_folders`, `mail_create_draft`, `mail_send_draft`), named like Outlook's; sending asks the
  person each time through the harness's approval. See "Ask an agent" for the tool used to read the message.

## Reading

- Choosing a thread reads it in full (`users.threads.get`, `format=full`); lists read headers only
  (`format=metadata`). Opening an unread thread marks it read in Gmail too, as mail apps do
  (`MailReadSync`); the request goes on when another thread is chosen, and a change Gmail refuses takes
  back only that thread's change. Messages an agent reads through its tools stay as they are.
- Earlier messages fold to a line; the newest stays open. A message's HTML is drawn with page scripts off,
  no cookies or storage (a non-persistent data store), and nothing fetched from the network until
  **Show images** is chosen for that message, so a tracking pixel does not tell the sender it was read:
  a content rule blocks every `http` and `https` load, the page's policy allows only inline images and
  styles, and links that would connect ahead of time are taken out. If the rule cannot be made, the
  message's text is shown instead of its HTML.
  A chosen link opens in the mailbox's browser panel (see "Links"). The page is as tall as its content and
  scrolls with the thread. A message without HTML shows its text.
- On Windows a message's page is a WebView2 page in a private profile. The app answers every request itself: the
  message's document, and before **Show images** nothing else, so pictures, styles, fonts and frames of the web get a
  refusal. The document carries its policy as a response header too, so none of its scripts run. It is served at an
  `http` address that exists nowhere (`mail.invalid`), because a page at an `https` address may not show the `http`
  pictures older mail names. Where WebView2 is missing or its process ends, the message's text is shown.
- The thread's bar: **Ask an agent**, Archive (in an inbox), Mark as read or unread, Star, and
  **Open in Gmail**, which opens the thread on Gmail's web app in the mailbox's browser panel (see "Links"), as
  the account (`authuser`).
- **Spam and Trash** are told apart: their folder symbols are red, their list says that Gmail deletes such
  mail after 30 days and draws its rows dimmer, and a thread read there says where it is across its top.
  Spam offers **Not spam** (back to the inbox) and Trash **Move out of the Trash** (`threads.untrash`)
  in Archive's place, and neither offers **Ask an agent**.

### Reading in the next design

`NewDesign.isOn` adds these to a message on the Mac and, with the same shared rules, on Windows. The released thread
stays as it is, and the phone doesn't have them yet.

- **Images** stay blocked as above. The line over a message that names any offers **Load Images Once**, which holds
  until another thread is chosen, and **Always Load from** the sender, which keeps the sender's address for that
  account ("What is kept"). The More menu of a thread with such a sender has **Block Images from** to take it back. In
  Spam the kept senders load nothing, and only **Load Images Once** is offered. Where the open thread is decides this, not
  the list it was opened from (`MailWindowState.readingRole`), so spam found by a search or among a person's mail stays
  spam, also once the search is cleared or another mailbox is chosen. A thread only partly in Spam, or whose mailbox isn't known, trusts no sender
  either and offers no Unsubscribe.
- **Unsubscribe** shows over a message whose sender named a way in `List-Unsubscribe` (RFC 2369), except in Spam and on
  the account's own mail. `MailUnsubscribe` reads the header the same way for every service and takes the first of these:
  one click (RFC 8058: `List-Unsubscribe-Post` says `List-Unsubscribe=One-Click` and an `https` address is named), then a
  `mailto:`, then a web page. A header over 8 KB, a control character, an address of this computer or its network, and a
  `mailto:` with any field but one recipient, a subject and a body name no way.
  - One click and mail ask first, naming the server or the recipient, the subject and the account. One click is a
    `POST` from this computer without cookies or a referrer, to public addresses only. It follows at most five
    redirects that keep the `POST` (307, 308); any other answer but a success is shown as a failure, with
    **Open Page**. Mail is sent from the account itself, as a draft sent at once.
  - A web page opens in the mailbox's browser panel, where the person finishes it.
  - `MailboxCenter.unsubscribes` remembers each request by account and message until Yardlet ends, so a message that is
    left and opened again, or opened in a second window, doesn't ask twice. A failure of a message that is no longer
    shown is told in the line at the foot of the window that asked.
- **Print…** (⌘P) and **Save as PDF…** in the More menu take the thread's unfolded messages (`MailPrintDocument`), one
  after another on white paper, and not the text of folded ones. Only pictures that the message shows are fetched, up to
  200, and put into the page as data; the page itself may connect to nothing, so a blocked picture prints as its empty
  place. ⌘P does nothing while a message is written, a file is open, several threads are chosen or another print is under
  way. On Windows Ctrl+P prints. `MailPrintPage` holds the page in the private profile of the messages' pages and answers
  every request itself. `MailPrintCover` lays it over the thread with WebView2's own print preview, and the page's
  `afterprint` takes it away again, as Escape and **Close** do. The page lives two minutes longer, so that a job handed to
  the printer is finished. A PDF is made without a preview, on Letter where Windows is set to it and on A4 elsewhere. Such
  a preview is left out of the print windows told to agents and paired computers (`WebPagePrints.leaveOut`).
- **Dark appearance and text size.** An HTML message keeps its own colors on white paper in both appearances, since a
  sender's colors are chosen for white. A message without HTML follows the appearance. Both grow with the app's text
  size. On Windows that is the text size in Windows' settings, which WebView2 applies to the page by itself; the page's
  height is multiplied by it (`WindowsTextScale.pageHeight`).
- **An attached message** (`.eml` or `message/rfc822`) opens in the thread's place like any other file, as a message with
  its sender, date, text and files (`MailEnclosedMessage`). Its images are always blocked, for a kept sender too, and it
  has no Reply, Archive, Delete, Move or Unsubscribe, since it is a file and not mail of an account. A message inside it
  opens the same way, down to five. One past that, over 25 MB or without a header of a message offers only
  **Open in Another App**. On Windows each message opened this way lies over the one before it, which keeps its place
  until Escape or **Close** uncovers it.

## Changing mail

- `MailboxCenter.change` archives, deletes, reports as spam, moves, stars or unstars, marks read or unread, marks
  not spam and moves out of the Trash one thread or many. The lists change at once, in one assignment per list
  (a hundred threads moved redraw the lists a few times, not a hundred), and the threads go to each account's
  transport together: Gmail's thread calls, Graph's message calls and IMAP's commands per folder, a few at a time.
  What an account refused comes back to the lists where it was, with why (`MailChangeOutcome`); what it did stays
  done. A thread whose ID the move changed, as IMAP's does, is listed under its new ID once the mailbox it went to
  is read again.
- Gmail: Delete is `threads.trash`, Report spam adds `SPAM` and removes `INBOX`, and a move adds the label moved to
  and removes the one moved from (All Mail adds and removes none). Out of the Trash, `threads.untrash` is followed by
  the label moved to, or by taking `INBOX` away when it goes to All Mail. `SENT` and `DRAFT` are never added or
  removed, and no service moves mail into Sent or Drafts. Before anything that moves a thread its labels are read
  (`GmailMovePlan`): mail already where it would go is left alone with nothing to undo, and Undo puts back `INBOX` only
  on a thread that had it. Only the `gmail.modify` scope the account already has is
  used. Graph moves messages (`deleteditems`, `junkemail` or the folder's ID). IMAP is under
  "Mail accounts over IMAP". A move goes only to a mailbox of the same account; another account's is refused
  before anything is sent, and so is a change the account's service can't make (`MailAbilities`).
- **Undo.** Each change the person made is a step, newest last, kept until Yardlet quits (at most 100;
  `MailUndoStack`). The newest step is offered for five seconds, then stays for the next Undo. Undo takes back only
  what was done: read and star only on the threads that changed, a move back to the very mailbox it came from, a
  delete or spam report back where it was (the labels on Gmail, the messages' folder on
  Graph, the IDs `COPYUID` gave on IMAP). What an undo could not take back stays as a step of its own, offered again
  without the five seconds. One Undo waits for the one before it, and when a move gives a thread or its messages new
  IDs, the steps still kept follow them. Once a thread is back, the lists it left that a window has open are read again. An
  automatic change, such as marking an opened thread read, is not a step.
- **A list read while mail changes** (`MailChangeLog`). A list that arrives from the service may be older than a change
  made while it was read: each change under way then, or done since the reading began, is made to it again before it is
  shown. What a change under way would put back if it fails is kept from that same list, so a refused thread returns to
  the inbox or the promotions it belongs in now without another reading. A reading that began before the newest one
  shown is dropped: it tells of no new mail, and the watch asks again. A next page asked for before its list was read
  anew is dropped as well and asked for again from the new list, three times at most; after that the list's foot offers
  **Load more**. A change that fails takes back only itself: the
  changes made to the same thread after it, done or under way, are made again to what comes back. A refused
  star or read mark never adds a thread to a list it has left, and a refused move never brings back what another move took
  since. Each change keeps what it took off or added to a mailbox's unread number, thread by thread: nothing for mail
  not loaded yet, and nothing any more once the service's number has a later read mark of the same thread, or a later
  change that took it out of that mailbox; a move between two labels leaves the inbox's alone. A refusal gives back just
  that. Numbers read from the service while changes are under way have theirs added, then are read once more when those
  are done. What would take a number below 0 is kept as one sum for the mailbox (`MailUnreadHeld`) and used up before
  a refusal adds to the number, so it does not matter which of several threads was refused. A search's results are kept as the service gave them, with
  the changes made since put on top in order (`MailResultChanges`), so refusals in any order leave what the service has. Threads moved from many mailboxes at once change every list in one pass.
- **Mailboxes.** Labels on Gmail (`labels`, a nested one named `Parent/Name`; renaming one renames those under it),
  folders on Graph (`mailFolders`, `childFolders`) and folders on IMAP (`CREATE`, `RENAME`, `DELETE`, named in
  modified UTF-7 under the parent's delimiter) are made, renamed and deleted; the system folders are not. A name is
  refused when it is empty, longer than 200 characters, or holds a control character, `*`, `%` or the server's
  delimiter. Deleting a Gmail label keeps its mail; deleting a Graph or IMAP folder deletes what is in it
  (`MailAbilities.folderDeletion`), and its count (`messageCount(in:)`) can be shown first.
- **Empty.** The Trash and Spam of a Graph or IMAP account can be emptied: Graph deletes each message for good
  (`permanentDelete`, 20 to a `$batch`, from the first page again after each batch and on to the next page when a page
  holds only refused mail), IMAP marks that folder's messages `\Deleted` and expunges them.
  What the service refused is counted and said, never reported as deleted. Gmail has no call for it, so its
  mailboxes offer the folder on Gmail's web app instead (`folderWebURL`, a label by its whole name). Emptying and deleting a mailbox can't be
  undone and are not Undo steps.
- **Promotions and social.** With `Yardlet.mailGroupsPromotions` on in the next design, an account whose service sorts mail keeps the
  sorted mail out of its inbox and in a list of its own (`MailboxSelection.promotions`): Gmail's `CATEGORY_PROMOTIONS`
  and `CATEGORY_SOCIAL`, Outlook's Other inbox (`inferenceClassification`), and Gmail over IMAP through
  `X-GM-RAW` when the server offers `X-GM-EXT-1`. Other IMAP servers don't sort mail, and their inbox stays whole.
- **Search with conditions** (`MailSearchQuery`): words, sender, recipient, subject, a file, a time span, an account and
  a mailbox, and `from:`, `to:`, `subject:` and `has:attachment` typed with the words. Gmail takes them as its own
  search (`q`), Graph as KQL (`$search`) or, without words, a `$filter`, and IMAP as `UID SEARCH` criteria
  (`X-GM-RAW` on Gmail). What a service found is shown as found; only IMAP's results are narrowed to those with files,
  which its search can't ask for. A search with no words or conditions asks nothing. Quotation marks, backslashes
  and line breaks typed in a search are escaped or dropped before they reach a server, and a word with a colon, a
  parenthesis or, for Gmail, a dash goes in quotation marks, so it is searched as text.

## Files in a message

- A message lists its files under its text: a picture or PDF as a small preview, anything else as its kind's
  icon with its name and size. A picture the body shows where its `cid:` points is left out of the list once it is
  placed in the body (`MailPictures.placing`, within the 5 MB a message's pictures may take); one that did not fit
  stays listed. An IMAP message too large to read whole (over 4 MB) lists every named part but its text, an `inline`
  one too, and places the pictures its body names from their own parts. Until a small preview is drawn, and where it
  can't be, its place holds the kind's icon. Windows draws a PDF inside Yardlet itself, so there a PDF keeps its icon
  until the person has opened it once (`MailFileTile`, `PDFPages.firstPage`).
- Choosing a file opens it large in the thread's place (`MailAttachmentPreview`, `MailAttachmentPane` on Windows).
  The arrows, or the left and right arrow keys, go to the same message's other files, and Escape closes it; on the
  Mac the keys are left to a text field being edited. Pictures, PDFs, films and sound are drawn with the same views
  as a workspace file (`WorkspaceFileMediaView`, and `FilePreviews` and `PDFPages` on Windows); on the Mac any other
  kind Quick Look draws is shown through it, except an HTML file (`.html`, `.htm`, `.xhtml`, `.xht`, `.shtml`, or
  sent as `text/html` or `application/xhtml+xml`): Quick Look fetches the pictures and styles such a file names on
  the web, so it is drawn as a message's HTML is, with nothing fetched, and its links open in the mailbox's browser
  panel (`MailAttachmentPage`). A drawing (`.svg`, `.svgz`, or sent as `image/svg+xml`) fetches what it names on the
  web through Quick Look too: it is listed as a file rather than a small preview and is drawn large as a picture
  (`<img>`) in that same page, where a drawing fetches nothing. Web archives and saved messages (`.webarchive`, `.mht`, `.mhtml`, `.eml`) are neither
  previewed nor drawn small by Quick Look (`MailHTMLDocument.forbidsQuickLook`, which holds HTML files and drawings as
  well); the Mac's next design reads an `.eml` itself ("Reading in the next design"). On Windows texts, tables and Markdown
  (`.txt`, `.log`, `.json`, `.csv`, `.md` and source files) are shown as an agent's file is (`FileContentPreview`), and
  Word and Excel files offer only **Open in Another App**. A kind nothing here draws offers only **Open in Another
  App**. On Windows a file that would run when opened offers **Show in File Explorer** in its place
  (`WindowsFileExplorer.openOrReveal`). A file's kind is read from its name as text only, never by asking the file
  system about the sender's name.
- On Windows the thread stays as it was behind an open file, with its scrolling place, its unfolded messages and its
  shown pictures, and closing the file gives the keyboard back to the file's button (`MailFileRules`).
- **Save…** asks where to put one file; **Save All…**, shown with two or more, asks for a folder and gives a file
  whose name is taken a number (`quote 2.pdf`), choosing the name once the file is read and never writing over one
  that appears meanwhile. On the Mac a file can also be dragged out to the Finder, and its menu opens, opens in
  another app or saves it. On Windows the system's own save and folder dialogs are used.
  A file that is replaced stays until the new one is written in full. A save goes on when another thread is chosen or
  the window leaves the mailbox (`MailFileReading`); one that fails says so, and one that is cancelled says nothing.
- In the next design pictures and PDFs come first and the other files start a row under them, and the arrows and
  the count follow that order (`MailAttachmentFiles.inShownOrder`). **Save All…** is a gray button. While a button
  stands in the middle of an open file (**Download**, **Open in Another App** or **Try again**), **Save…** is gray and
  the header has no second **Open in Another App**; a file that is shown has both in the header
  (`MailAttachmentStage`, `MailAttachmentHeader`).
- After a refresh a file is known again by its message, its place there, its name and its size, since a service may
  give it another id.
- A file is read only when it is shown, saved or dragged, through the transport's `attachment(_:of:limit:progress:)`:
  Gmail's `attachments.get`, Graph's `attachments/{id}/$value`, and IMAP's `BODY.PEEK` of that part (or of the whole
  message when it is small). Each read names the most it takes, and the transport stops there with
  `ConnectorResponseLimit` whatever size the message listed: 10 MB for a preview of a picture or PDF listed at 10 MB
  or less (read when the list is shown, two at a time), 25 MB for a file shown, and 150 MB once **Download** is
  chosen or the file is saved or dragged. A file listed over 25 MB, or found to be while it is read, shows its size
  first and is read only when **Download** is chosen. **Cancel** stops any read in progress. A file over 150 MB is
  not read; the message's page on the service gets it. An account from another computer is read the same way, through
  that computer, with the same three limits; one whose computer doesn't read files for others lists names and sizes
  only.
- A file read to be shown is written with its safe name (`MailAttachmentDownload.safeName`, shortened on Windows,
  where a path has less room, and readable only by the person) into a folder of this launch's own,
  `yardlet-mail-view-<id>` in the temporary folder, and marked as downloaded: `com.apple.quarantine` on the Mac, the
  Mark of the Web on Windows (`DownloadMark`). A saved copy carries the same mark, and so does a picture saved with
  **Save Image…** from the image viewer when it came from that folder. The folder's files go, and reads in progress
  stop, when the thread closes or another is chosen and when the window leaves the mailbox for a task, the calendar or
  notes, or once a save that still needs them has ended; the folder goes when Yardlet quits, and one left by a launch
  that ended without quitting once it is 12 hours old, when the mailbox next starts (`MailAttachmentFiles`,
  `MailAttachmentViewer`). Cleaning up removes a link or junction found there, never what it points to, and a link in
  the folder's own place is refused.

## Links

- A link chosen in a message, and **Open in Gmail** or **Open in Outlook**, open in a new tab of the mailbox's own
  browser panel beside the thread (`AppModel.openMailLink`), as a task's side panel sits beside its conversation:
  the same tab strip, browser pane, tab menu and widths, its tabs in the title bar's row. The thread stays beside
  it. Its **+** opens another tab, and closing the panel closes its pages, since the mailbox has no button that
  shows it again. It holds up to nine tabs; a link past that opens in another browser. A `mailto:` link goes to the
  computer's mail app.
- The panel belongs to no task (`TaskWorkspaceStore.mailID`): no agent's browser tools list or use its tabs, and
  what one of its pages waits on (a dialog, a passkey) shows over the panel and on its tab, not on a task's row or
  in a notification. Its pages open in the default browser profile (`Browser/Default`), with the person's own
  sign-ins, and it never takes a profile of its own, having no agent (docs/BROWSER_SESSION_ISOLATION.md,
  "Rules").
- The panel is kept in memory only: its tabs are not saved and are gone once Yardlet quits. The pages it showed go
  to the address field's history as any page does. Turning the mailbox off closes it.
- **Ask an agent** names the thread, not the panel's pages; to have an agent work on a page, open it in the task's
  own browser.
- Links other apps hand Yardlet as the default browser still open beside the task the window shows
  (docs/BROWSER_HOST.md, "Default browser").

## Writing

- **New message**, **Reply**, **Reply All** and **Forward** write in the thread's place: To, Cc, Bcc
  (behind its button), Subject, files and the text. A reply is addressed as mail apps address one (the
  sender or Reply-To; for all, everyone else on the message but the account), its subject gets one
  `Re:`, and it carries `In-Reply-To` and `References` and the quoted original. A forward carries the
  original's files.
- What is written is saved to the account's Drafts ten seconds after the last change and when it is
  closed; saves run one after another, so a message is one draft. A message left as it was opened (a
  reply opened and closed) is not saved. **Discard** deletes that draft.
- **Send** waits five seconds, during which **Undo** takes the message back to the editor and Discard and
  Close are off. Then Undo goes and the message is on its way: it is saved if it changed, the draft is
  sent (`users.drafts.send`) and the thread is read again. A failure leaves the message open with why. The person's Send is the confirmation; an
  agent's sends still go through its harness's approval.
- A draft in a thread, the person's or an agent's, offers **Send**, **Edit** and **Discard**. Send on a
  draft shows it with Undo and sends it as it was saved, without saving it over, so a draft an agent
  wrote in HTML goes as it is. Edit continues it as text with its recipients, blind copies and files; a
  draft with files is replaced in place through the upload endpoint, its files read from it again.
- One draft is written in one window. While another window has it open, Send, Edit and Discard on it say so and do
  nothing, since Gmail and Outlook write over the draft and the window that saves last would replace the other's words.
  A window that left its mailbox (on the Mac: whose Mail tab was closed) without a change to the draft lets it go,
  once its last save has ended.
- A draft that was sent or deleted elsewhere while it is open here is saved as a new one at the next save (Gmail and
  Outlook answer 404 for the old one). When only the draft holds its files, the save fails and says why instead. Send
  then says once that the draft is gone, and sends the new one only when Send is pressed again, so a message that was
  sent elsewhere doesn't go out a second time by one press. Over IMAP every save makes a new message, so a draft that
  was changed here after it was lost goes at the first press there.

### Writing in the next design

On the Mac, `NewDesign.isOn` adds the following to writing. The released composer stays as it is.

- **Inline reply and detail-pane writing.** **Reply** and **Reply All** open in a floating card below the thread
  (`MailDesignInlineReply`), addressed from the receiving account, while the thread stays visible above it. **New
  message** and **Forward** open in the detail pane (`MailDesignCompose`).
- **Rich text and multipart sending.** Bold, italic, links (`http`, `https` and `mailto` only; other schemes are
  rejected), bulleted and numbered lists, and inline images (`cid:`) are edited in `MailRichTextEditor`, with macOS
  continuous spellcheck enabled and quoted reply or forward text directly editable. Pasting normalizes rich text to
  Yardlet's body style, stripping foreign fonts, colors, backgrounds and scripts; ⇧⌥⌘V pastes plain text only.
  Outgoing messages send both plain text and sanitized HTML (`multipart/alternative`, wrapped in `multipart/related`
  for inline `cid:` parts and `multipart/mixed` for file attachments) over Gmail API, Outlook Graph (HTML body with
  inline `fileAttachment` items) and IMAP/SMTP, as well as over the remote protocol (§15.38).
- **Drag-and-drop and pasted images.** Dragging files onto the composer or pasting images attaches them as removable
  chips after size and count checks (25 MB total, at most 20 files). Pasted images are staged in a launch-scoped
  temporary folder (`yardlet-mail-compose-<id>`, `MailAttachmentStaging`) and removed immediately when the chip is
  removed or the draft is discarded or sent; leftover folders older than 12 hours are cleaned on launch.
- **Recipient autocomplete.** Typing in To, Cc or Bcc suggests addresses (`MailRecipientField`,
  `MailRecipientDirectory`) from loaded mail, a lazy first-compose read of recent Sent mail, and Apple Contacts when
  that connector is connected and authorized. Suggestions stay strictly in memory and clear when an account is removed
  or the mailbox is turned off.
- **Per-account signatures.** Each mail account can store one signature under Settings › Connectors
  (`MailSignaturesStore`, `MailSignatureSheet`), appended cleanly to both plain text and HTML on new messages, replies
  and forwards, swapped if the sender account changes, omitted when blank, and removed when the account is removed.
- **In-place AI drafting.** **Ask an agent to draft** (`MailAIDraftCard`, `HarnessMailAIDrafter`) drafts in place
  without creating or opening a task. The user picks an available harness that supports tool-free execution and gives
  an optional short instruction. Only the thread context, the user's own typed draft (with quoted replies stripped),
  and the drafting instruction are passed, with Subject, Recipients, and mail messages framed inside a random
  per-request untrusted-data boundary (`MailAIDraftPrompt`). Harnesses run with zero tools (native no-tools options
  and/or OS-level process fencing blocking user-home reads in an empty temporary workspace with all permission prompts
  denied; harnesses whose runtime cannot disable tools are excluded). Replacing an existing user draft can be undone
  with ⌘Z or the inline **Undo** button, in-flight drafting can be cancelled, and errors or usage limits are shown
  inline.

## New mail

- While Yardlet runs and the mailbox is on, each account is asked every minute what changed in its inbox
  (`users.history.list` from the cursor, 2 quota units). No model is asked anything. A change reads that
  inbox's first page again, and the cursor moves on only once it was read, so what arrived is still told
  after a failed read. A cursor Gmail no longer has (a week or more old) reads the inbox again
  without telling anything. A failure waits twice as long each time, up to ten minutes; a refused sign-in
  shows on the account and stops its watch until the account answers a refresh again. Once the watch hears
  from an account whose folders or inbox could not be read, as when Yardlet starts at login before the
  network is up, it reads them again, so the failure does not stay until new mail or Refresh. The return of the
  network ends the wait after failures at once.
- Unread mail that came into the inbox, not sent or drafted by the account and in Gmail's Primary
  category, is told as a system notification through the same permission as task notifications: the
  sender (and the account with several) and the subject with its first words, or one count for more than
  three at once. Nothing is told while a window shows the mailbox and Yardlet is the active app; the Mail
  word is marked while no window has shown what came, whatever an account's choice below.
- Each account has its own choice in Settings › Notifications › New mail: **Off** tells nothing, **Favorite people
  only** tells mail whose latest non-self sender is a person in the mailbox's favorites (by address, in any account),
  and **All mail** tells all of it. A new setup starts Off. A copy that told new mail before the choice existed (the old
  switch on, or left at its old default of on with the mailbox used) carries on with All mail once for the accounts it
  already had, while accounts added later start Off; the old switch is removed then. Promotions and Social never ring:
  Gmail's API leaves them out of what arrived, Outlook leaves out its Other inbox, and Gmail over IMAP reads its
  promotions before telling, telling nothing when that read fails. Agents' `update_setting new_mail` sets every
  account at once; `list_settings` says `per_account` while connected accounts differ.
- Clicking a notification brings Yardlet forward and shows the thread in All inboxes.

## Ask an agent

**Ask an agent** starts a chat with the subject, sender, account, identifier and suggested reader in the
composer. The message body stays out of the prompt. For a Gmail API mailbox, the reader is
`gmail_get_thread`. For Gmail over IMAP, Yardlet uses the same reader when Gmail supplies its thread ID
(`X-GM-THRID`) and the mailbox account list includes a Gmail connector with the same address. It converts
the decimal IMAP thread ID to Gmail's hexadecimal ID. Otherwise, for an IMAP-only account, the handoff
names `mail_get_message` and the latest non-draft message. Outlook uses its own message reader.

## From another computer

Another computer's window onto this one shows this one's mailbox under the same words, read and written through this
one while the mailbox is on here and the other has its Mail and Calendar permission (Settings › Remote › Paired
devices). The other computer keeps what it reads in memory only and a message being written as above, in the folder
of what that computer's window last showed, sends a draft's files up to this one to attach, opens
links in its own browser and tells of no new mail; this one tells its own (docs/REMOTE_PROTOCOL.md, "15.38 The host's
mail and calendar"). Either may be a Mac or a Windows PC.

What the other computer can do with an account follows what this one tells of it with its accounts
(`RemoteMailTransport`): deleting, reporting spam and moving, making, renaming and deleting mailboxes, emptying the Trash
and Spam (or Gmail's web page for it), promotions kept apart, search with conditions and reading files, each as the
account can here. Many threads change in one call, whose answer names each thread done, under the ID it was asked for
and with the ID it has now (which a move on an IMAP account changes and Undo uses), and each thread refused, with why. A computer with an older
Yardlet tells none of these, and the other computer then offers only the changes that came before them (read, star,
archive, not spam, out of the Trash), one call for each thread, lists files by name and size and shows no favorites.
This one checks every call again as its own window would: a move goes only to a mailbox of that account and never
into Sent or Drafts (for one thread as for many) unless it is an Undo, only a mailbox the person made is renamed or deleted, only the Trash
or Spam is emptied, and a file is read within the limit the call names, from an account this one still reads: a read
still going is cancelled once its account is removed or the mailbox turned off, and a file held for its next parts is
let go at once, whether or not the other computer's window is open. A file that comes from the service after such a
change, or one held from before it, is neither sent nor kept, even when the mailbox is turned on again. An account that must be
signed in again says so on the other computer, naming this one's Settings › Connectors. The favorites are this
computer's: the other one shows them and its changes are saved here, each made on the list as this computer last told
it. Adding or removing one is made again on the newer list when another computer changed it in between, so neither change
is lost; a new order is refused then, and the newer list is shown. A
favorite past the 50 is refused with a message, never dropped. Every window that follows the mailbox hears of them.

## Code

| Location | Contents |
|---|---|
| `Domain/Mail.swift`, `Domain/MailComposition.swift`, `Domain/MailRichText.swift`, `Domain/MailSignatures.swift`, `Domain/MailAIDraftPrompt.swift` | Accounts, folders, threads and messages; the transport contract (`MailAccountTransport`); addresses (`MailAddressList`); what is being written, rich-text sanitization, per-account signatures and untrusted-mail AI draft prompts |
| `Domain/MailOperations.swift`, `Domain/MailSearchQuery.swift` | What a service can do (`MailAbilities`), a batch's results, a mailbox name's check; a search's conditions in each service's words |
| `Domain/MailFavorites.swift`, `Presentation/MailboxCenter+Favorites.swift` | Favorite mailboxes and people, checked and kept in Yardlet's defaults, or on the host for a remote window |
| `Remote/RemoteMailWire.swift`, `Remote/AppModelRemoteBridge+MailCalendar.swift`, `Remote/AppModelRemoteBridge+MailMore.swift`, `Remote/Client/RemoteMailTransport.swift` | The mailbox for another computer: the calls' shapes, the host's answers and checks, and the other computer's transport |
| `Connectors/GmailMailTransport.swift`, `Connectors/GmailMailTransport+Folders.swift`, `Connectors/GmailMailTransport+Moves.swift` | The Gmail API behind the contract: folders and labels, lists, threads, label changes, drafts, history; making and changing labels |
| `Connectors/OutlookMailTransport.swift`, `Connectors/OutlookMailTransport+Changes.swift`, `Connectors/OutlookMailTransport+Folders.swift`, `Connectors/OutlookMailTransport+FolderTree.swift` | Microsoft Graph behind the contract: folders, conversations, per-message changes and moves, replies from Graph's own, the inbox's delta; folders, the Other inbox, search and emptying |
| `Connectors/IMAPMailTransport.swift`, `Connectors/IMAPMailSession+Changes.swift`, `Connectors/IMAPMailSession+Folders.swift` | IMAP and SMTP behind the contract: the account's connection (`IMAPMailSession`), folders by role, messages as threads, flags and moves, drafts in Drafts, sending and the Sent copy, the inbox's `STATUS`; changes per folder, `X-GM-RAW`, search, folders and emptying |
| `Connectors/MailServerPreset.swift`, `Connectors/MailAccountTools.swift` | The services' servers and setup steps; the tools an IMAP account offers agents |
| `Domain/IMAPClient.swift`, `Domain/IMAPResponse.swift`, `Domain/SMTPClient.swift`, `Domain/MIMEMessage.swift`, `Domain/MailSocket.swift` | The IMAP and SMTP clients, reading the server's responses, reading MIME, and the byte stream they use (`Platform/macOS/MacMailSocket.swift` on the Mac) |
| `Domain/MailStreamCalls.swift`, `Platform/macOS/MacMailSocket.swift`, `Platform/Windows/WindowsMailSocket.swift` | The connections on the Mac and Windows, and ending what waits on one that closes |
| `Presentation/Connectors/MailAccountDraft.swift`, `MailAccountWords.swift`, `Views/AppShell/MailAccountSetupPage.swift`, `WinUI/MailConnectorPage.swift` | Adding an IMAP account: what is typed and its words, and the page on the Mac and on Windows |
| `Presentation/MailboxCenter.swift`, `Presentation/MailboxCenter+*.swift` | The app's mailbox (`MailboxCenter`): accounts and opened threads, then lists and pages, the watch, writing, changes and Undo, the lists' local state, mailboxes, and search, a file each |
| `Presentation/MailUndoStack.swift`, `Presentation/MailChangeLog.swift`, `Presentation/MailResultChanges.swift`, `Presentation/MailFolderIndex.swift` | Undo's steps and the newest one's five seconds; the changes under way or just done, made again to a list that arrives late; the same for a search's results; an account's mailboxes by ID and role, and which of them a change touched |
| `Presentation/MailWindowState.swift`, `Presentation/MailWindowState+*.swift` | A window's view of the mailbox: what it shows and chose, changes from it, writing and sending |
| `Presentation/MailListPicks.swift`, `Presentation/MailPromotionsLine.swift`, `Presentation/MailFolderPanelLine.swift`, `Presentation/MailFavoriteStrip.swift`, `Presentation/MailFolderActions.swift`, `Presentation/MailThreadMenu.swift`, `Presentation/MailThreadOrigins.swift`, `Presentation/MailDragHold.swift` | The next design's list: several threads chosen and the filter, the promotions row, the lines of the mailboxes, favorites, what a mailbox and a thread offer, where a thread is and may go, and what a drag holds |
| `Domain/MailUnsubscribe.swift`, `Connectors/MailUnsubscribeRequest.swift`, `Presentation/MailboxCenter+Unsubscribe.swift` | The ways a sender names to unsubscribe; the one-click request; sending either |
| `Domain/MailPictureSenders.swift`, `Presentation/MailboxCenter+Pictures.swift`, `Presentation/MailReadingState.swift` | The senders whose images always load; what one thread's reading holds: messages unfolded, images loaded once, and unsubscribing |
| `Presentation/MailEnclosedMessage.swift`, `Domain/MIMEDate.swift`, `Views/Mail/Design/MailEnclosedMessageView.swift` | An attached message read as a message, and its date |
| `Presentation/MailPrintDocument.swift`, `Presentation/MailPrintPictures.swift`, `Views/Mail/MailPrinting.swift` | The page a thread is printed or saved from, its pictures, and printing it |
| `WinUI/MailPrintPage.swift`, `WinUI/MailPrintCover.swift`, `Platform/Windows/WindowsMailPrint.swift` | Printing it on Windows |
| `WinUI/MailMessageBar.swift`, `WinUI/MailSenderName.swift`, `WinUI/MailEnclosedPage.swift` | A message's bars, its sender's menu and an attached message on Windows |
| `Views/Mail/Design/` | The next design on the Mac: the list, its mailboxes, favorites, drags, notices and keys, and the thread, its messages' lines (`MailMessageBars`) and paper (`MailMessagePaper`) |
| `Presentation/MailText.swift`, `Presentation/MailListProjection.swift` | Names, subjects, times and the hand-off text; the folder list's lines, what a list says and a sender's mark |
| `Presentation/MailHTMLDocument.swift` | The document and policy an HTML message is shown with, and whether it names anything on the web |
| `Presentation/MailAttachmentViewer.swift`, `Presentation/MailFileReading.swift`, `Presentation/MailAttachmentStage.swift`, `Presentation/MailAttachmentFiles.swift`, `Connectors/MailAttachmentDownload.swift` | A window's files: reading them once, the 25 MB question, progress and cancelling, saving; one thread's reading, which a save keeps alive; the launch's preview folder and its cleanup; safe names and the download mark |
| `Views/Mail/MailAttachmentList.swift`, `Views/Mail/MailAttachmentPreview.swift`, `Views/Mail/MailAttachmentPage.swift`, `WinUI/MailAttachmentPane.swift`, `WinUI/FileContentPreview.swift`, `WinUI/MailFileRules.swift` | A message's files and a file shown large, on the Mac and on Windows; an HTML file drawn without the web; on Windows also texts, tables and Markdown, and where the keyboard goes and how the header is laid out |
| `AppModel+Mailbox.swift` | Following the setting and the connectors, notifications and their clicks |
| `AppModel+ExternalLinks.swift` | Where a link chosen in mail opens (`openMailLink`), and closing the mailbox's browser panel (`closeMailBrowser`) |
| `Views/Mail/` | The sidebar (`MailSidebar`, `MailFolderTree`), the thread (`MailContent`, `MailThreadView`) and its browser panel (`MailWorkspace`), HTML (`MailHTMLBody`) and writing (`MailComposeView`) |
| `WinUI/Mail*.swift`, `WinUI/SidebarMailRow.swift` | The same on Windows: the place itself and its browser panel (`MailPane`), the list (`MailListPane`, `MailFolderList`, `MailThreadRow`), the thread (`MailThreadPane`, `MailMessageBlock`), HTML (`MailBodyPage`) and writing (`MailComposePane`) |

Tests: `GmailMailTransportTests`, `OutlookMailTransportTests` and `IMAPMailTransportTests` (requests and answers
against a fake Gmail, a fake Graph and a scripted IMAP and SMTP server), `IMAPClientTests`, `SMTPClientTests` and
`MIMEMessageTests`, `MailboxCenterTests` (the
watch, sending, Undo and Drafts), `MailboxCenterChangesTests` (a hundred moved at once, failures put back, Undo's
steps and five seconds, moves within one account, promotions, recent searches), `MailActionSafetyTests` (stale and
foreign drags, a person's archived mail, failures after another list is shown, regrouping promotions, both designs on
one setting, nested Outlook folders and their limit, one menu for a thread), `MailChangeOrderTests` (changes that cross a
list being read, a search or a regrouping, and a move from 125 mailboxes in one pass), `MailMoveUndoTests` (Outlook's
messages put back one by one, also through another computer, and mail that did not move), `MailServiceChangesTests` and
`IMAPMailChangesTests` (each service's changes, mailboxes, emptying, search words, `X-GM-RAW` and a lost connection),
`MailHTMLBodyTests` (no remote content before Show images, nor from an HTML file or a drawing, whether its name or
its type says so, with a script or an `https` picture in it),
`MailUnsubscribeTests` (the header's forms and what is refused, the one-click request and its redirects),
`MailReadingTests` (the senders kept and forgotten, what is printed, an attached message and its limits),
`MailReadingRenderingTests` (a PDF that fetches no blocked picture, the paper in the dark appearance and at a larger text
size, an attached message that fetches nothing),
`RemoteMailMoreTests` (an older host's plain abilities, many changes in one call with what failed and an IMAP move's
new ID through Undo, a host's checks for one thread and many, a file in parts within its limit, a read cancelled
and a file neither sent nor held once its account is no longer read, a sign-in asked for, favorites kept on the host,
changed from two computers at once and refused past the limit), `NotificationRoutingTests` (an account removed while the mailbox is on or off), `MailAttachmentViewerTests` (a file read once and marked, the limit each read names and a file larger than it said, the arrows within one message, the folder emptied on close and on leaving the mailbox and cleaned after a launch without following links, names taken when saving all, a saved preview keeping its mark) and
`MailboxRenderingTests` (the list, a thread, writing, the hand-off, the folders and spam, and a link in the
mailbox's own browser panel with no task's panel taking it, drawn under `.build/mailbox-qa/` in both appearances at
1280×800 and 920×680).
