# Hearth for iOS

Mail, drive and notes of a [Hearth](https://github.com/permittivity2/hearth) suite on an iPhone or an iPad, through
the suite's API: one sign-in on the suite's own login page, then your mail (folders with their unread counts, a dot
and bold for unread, read, reply, forward, move, archive, flag, trash, select several to mark read or unread, archive
or delete, swipe right to archive after "Archive?", search across folders, drafts, attachments in and out, an outbox
that sends when the network is back), your drive (folders by id, open in Quick Look, save to the Files app, upload
from Photos or Files -- big files in parts -- new folder, rename, trash, a share link or the file itself through
iOS's share sheet), your notes (search, read as Markdown, edit, new, share the text), your contacts and calendar
(0.6.0) and a Search tab over everything the suite searches (mail, notes, files, calendar, contacts); each list
kept on the device so it opens at once; a best-effort check for new mail with a local notification; an optional **Entry Code** (0.15.0: a code or pictures that opens the app; `docs/entry-code.md`); the suite's invite box (0.4.0); **Hearth Chat** (0.13.0, alpha: end-to-end encrypted; since 0.15.0 it opens with this phone's own key and nothing is typed;
`docs/chat.md`). Native Swift 6 and SwiftUI, iOS 17 or newer, in the
suite's skin -- light, dark, or as the system is (Settings, Appearance; System by default). Apache-2.0.

**Supported devices:** iOS 17.0 or newer (the deployment target); **iOS 18 / iPhone XR** is the oldest phone it is tested for (Gardner's test phone, A12). Newer APIs are used only behind `#available` with a fallback (the compiler holds every call to the iOS 17.0 target): the iPad's top bar with Search as a search tab needs iOS 18 (iOS 17 has the plain tab bar); one iOS 26 refinement of the mail list falls back to the plain list. Hardware is asked at run time: the QR scanner only where VisionKit's DataScanner is supported and allowed (else the link is typed or opened), notifications only once allowed. Nothing uses Apple Intelligence, Writing Tools, Live Activities, the Action button, LiDAR or ARKit.

The stock build is Silver Linings' (`com.silverliningsllc.hearth`); nothing else in the code names a suite -- a fork
sets its own name, colour, default suite and bundle id in one file (below). It is published as source only: no
App Store build, no IPA.

## How it works
- **The suite is named by its base domain**: `api.<bd>` is the API, `login.<bd>` the OAuth 2.1 authorization
  server, `account.<bd>` the account page. The app learns the rest from the suite's `.well-known` documents
  (RFC 9728, then RFC 8414).
- **Sign-in is OAuth 2.1 with PKCE in `ASWebAuthenticationSession`** (RFC 8252): the app registers itself with each
  suite once (RFC 7591, a public client, redirect `<bundle id>:/oauth2redirect`), opens `login.<bd>` in the system's
  web sheet, the person signs in there -- the second factor, the trusted browsers and the consent page "Allow
  Hearth?" are the login's -- and the app trades the code for tokens. The password never passes through the app.
  **The sheet is private by default** (`prefersEphemeralWebBrowserSession = true`): iOS shows no "Hearth Wants to
  Use login.<bd> to Sign In" alert first, and nothing of Safari's is shared, so the password (and a second factor)
  is asked at each sign-in -- once per install, as the refresh token keeps the app signed in. "Shared with Safari"
  (Settings, or "Sign-in sheet" on the first screen) brings iOS's alert back and with it Safari's cookies: a live
  session at the login skips the password, a browser the suite trusts skips the second factor. Tokens live in the **Keychain** (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`) and
  refresh themselves, one refresh at a time (the suite rotates the refresh token; the app follows; a refused
  refresh signs the app out with a sentence). Sign out revokes both tokens at the suite (RFC 7009).
- **Several suites at once** (0.3.0): every attached account (a suite and the address signed in there) keeps its
  own session (Keychain items `session:<id>`), the suite's registration (`client:<bd>:<redirect>`, shared by the
  accounts of one suite), its copy on the device (one SwiftData store, keys prefixed `acct:<id>|`), its outbox and
  its `mail-changes` cursor. The mail list's header names the active account `username@basedomain` (shortened to
  `per..@mailmas..org` when there is no room) with a menu: every account with its unread count, the active one
  checked, then **Modify Hearth Domains** (attach another with the same sign-in, or detach one: its tokens revoked,
  its Keychain items, copy, outbox and notifications removed from the device, nothing on the suite). The other
  accounts' unread total shows in red beside the menu; the app icon's badge is every account's. Every account is
  polled (at the start, on the way back to the foreground, every two minutes while open, and in the background
  check) and notifies with its address as the subtitle; a tap switches to that account and opens the message.
  0.2.0's one session becomes the first account at the first start of 0.3.0, with its copy and outbox, no sign-in.
- **The invite box** (0.4.0, hearthd 0.113.0's `invites`, `invite-send`): as on the suite's pages, a field whose
  placeholder says "You have 5 invites left" ("Invites: unlimited" for an account an administrator made unlimited --
  never the API's 999; "Next invite in 3 days" when the rolling window's invites are all out, hearthd 0.117.0) and an **Invite** button, sitting under the INBOX title; on Drive, Notes,
  Search, Chat and Settings it is folded beside the title (an icon with the count; a tap opens the field in a popover).
  While the account may not invite the box is grey and says why ("Invites open in 12 days", "No invites left",
  "Invites are paused"; the suite's whole sentence under it in the popover). A refusal shows in the suite's words
  (not an address, an address of the suite, invited already); the count goes down at once and is asked again. It is
  per account: switching shows the other account's box. Six tabs: an iPhone shows Mail, Drive, Notes, Search and More
  (Chat, Settings; More's own bar is hidden there so only the tab's bar shows); an iPad's top bar shows Mail, Drive,
  Notes, Chat and Settings with Search as the search icon at its end (iOS 18's search tab). The titles of the folded screens
  are inline (iOS 26's large-title slot would hold the control too, but what it holds is not in the accessibility
  tree: VoiceOver could not reach it).
- **Reply from the right address** (0.5.0, hearthd 0.117.0's `mail-identities`): a reply, a reply-all and a forward
  go out from the address the original was sent to -- X-Original-To, To, Cc, then Delivered-To, as written there,
  matched without regard to case against the account's addresses: its own, any address at its own domain
  `<local>.<base domain>` (a masked address), an alias, any address at a domain whose catch-all is its -- else from
  the account's own address; a new message from the account's own. The **From** row at the top of the editor opens
  the account's addresses (searchable once there are more than eight: an account may hold well over a thousand, the
  list is lazy) and **Use another address**: type one, e.g. a masked address made up for this message at the own
  domain (tapping the `*@<local>.<bd>` row starts it). The app says whether it is one of yours; the suite may refuse
  one, and a refusal shows at the top of the editor in the suite's own sentence. The choice belongs to that message only;
  a saved draft keeps its From (`mail-draft-save` `from`), the outbox keeps it while offline. An older suite without
  the ability: the account's address and its own domain.
- **Contacts** (0.6.0, the suite's `contacts-*` abilities, hearthd 0.97.0 and later): the whole address book from the
  device's copy at once, then the suite's answer; a search box that filters as one types (names, company, emails,
  labels, notes; phone numbers by their digits), Favorites first, a section per letter with an index down the side, a
  filter by label, the trash with Restore. A card shows every phone (a tap calls), email (a tap opens a new message to
  it), address (a tap opens Maps), the birthday, links, labels and notes; Favorite, Edit, Delete (to the trash). An
  edit sends only the fields that changed, with the card's etag: a change made on a phone meanwhile is refused in the
  suite's words, nothing overwritten. **Every change goes through a queue on the device** (`HearthCache/ContactsQueue`):
  sent at once when the suite answers, kept when offline (shown at once, "1 change waits to be sent") and sent with the
  mail outbox on the network's return, the foreground and the start; a new card made offline carries a device uid
  until the suite names it; a refusal stays with Send again / Discard. The suite's photos are not fetched (the API
  gives a photo's type and size only): initials stand in. (0.7.0: photos -- see below.)
- **Calendar** (0.6.0, `calendars`, `calendar-events`, `calendar-event|add|update|delete`): Month, Week, Day and Agenda
  (60 days), Today, back and forward (or a swipe), each calendar on or off on this device, a new calendar for an
  account without one, the AI's suggestions from mail where the suite has them (Save / Dismiss). Times show in the
  device's zone (the API's times carry the suite zone's offset; a new event goes out with the device's offset; an
  event's page says when the two zones differ); a whole-day event's end is exclusive in the API and shown as its last
  day. An event's page has Edit and Delete; for a repeating one both ask **This event only** (the API's
  `recurrence_id`: an override or an EXDATE in the series' file) or **All events in the series**. Only changed fields
  are sent, with the etag. On an iPad the month's days carry their events' titles; on an iPhone dots, with the chosen
  day's events under the month. Writes need the network (no offline queue for events); the copy of every range looked
  at opens offline. (0.7.0: guests, reminders, invitations, calendar edits -- see below.)
- **The tabs in your order** (0.7.0): Search, Mail, Chat, Calendar, Drive, Contacts, Notes, then Settings by default;
  Settings, **Tab order** moves any of them (drag with Edit, or the arrows), kept per account on this device; Back to
  the standard order. An iPhone's bar shows the first four and More the rest (since 0.8.0 the app's own More: a list of the rest, a
  page chosen fills the tab, More tapped again shows the list -- UIKit's never told the app which page was chosen); an iPad's top bar shows the first four besides Search (its icon at the bar's end, where iOS
  puts a search tab), More the rest under a switch. The app always opens on Mail. Tabs appear only where the suite's
  index lists them. Search opens a contact or an event hit in the app (by the hit's own handles since hearthd 0.120.0).
- **0.7.0 (hearthd 0.120.0)**: **reply-from** defaults to mail-read's `reply_from` (the suite's reply identity)
  when the suite gives it, and every send says `from_chosen` -- true when the person picked the From (the suite then
  sends it as it is), false when the app only defaulted it. **Settings**: **Blocked addresses** (blocked-list with
  each block's `why`, search, block-address, unblock-address -- in the app, no browser), **Identities** (all of them,
  a hundred at a time as the list scrolls, searched by the suite; edit name, organization, reply-to, Bcc, signature,
  default; add; delete -- the suite's sentence when it refuses, the default included), **AI approvals** (each use with
  its notice in full; Agree sends the notice's sha, Withdraw; a use the suite does not set up says why). **Search**:
  a **Use AI** switch (Ask, `ai=1`) while the search's AI agreement is in force, the answer with the hits it cites;
  otherwise one line pointing to Settings > AI approvals. **Calendar**: guests -- any email address, required or
  optional, each one's answer -- mailed the invitation by the suite on save (what was mailed shows over the calendar),
  "Send the invitation again" for the organizer; reminders (minutes before; a notification -- raised on this device
  as a local notification for the next two weeks' events -- or an email the suite sends); **Invitations** from people
  of the suite with Yes / Maybe / No (an account without a calendar is offered one first); Edit calendars (rename,
  recolour, delete after a question); an event moved to another calendar from its editor; the suite's
  `occurrence_key` for one occurrence of a series. **Contacts**: the photo shown, set from Photos (a JPEG of 800
  points at most), taken off; the trash emptied or one card deleted for good, each asked first. **Import from this
  phone**: the phone's own contacts (iOS asks only when the button is pressed) copied into a store of this device
  alone, shown marked "On this phone only" and **never sent to the server** -- the screen says so: "Contacts imported
  here stay on this phone only. They are never sent to the server. Syncing contacts to the server will need an
  encrypted account." **Footer links**: links in a message are tappable; one of the current account's own suite
  (derived from the account, never a fixed domain) is handled in the app -- the click-to-block link lists the
  account's addresses the message came to with Block (block-address), "Add this to your calendar" makes an event from
  the message (or opens the suite's page in the app's web sheet), any other page of the suite opens in the app's web
  sheet; other links open the browser. Universal Links (a tap in another app opening this one) need the paid Apple
  Developer Program's Team ID and are not built: the suite would serve `/.well-known/apple-app-site-association` on
  `login.<bd>` and `calendar.<bd>` naming `<TeamID>.com.silverliningsllc.hearth` with the paths `/block/*` and
  `/app/m/*`, and the app would carry the Associated Domains entitlement `applinks:login.<bd>`, `applinks:calendar.<bd>`.
- **0.8.0 (hearthd 0.123.0)**: **every tab opens at its root** -- a tap on a tab, on the tab already open, or an
  action that switches tabs builds that tab afresh from the copy on the device (a message left open, a folder deep
  in the drive, a note behind its editor are not what the next tap shows). **Drive: Move to… and Copy to…** on a row
  (its menu or a swipe right) and for several at once (Select): a folder picker walked down from the top with New
  folder and "Move here" / "Copy here", folders included (`drive-move` with `to_id`, `drive-copy`); the suite's
  notice and each item that did not go; a move into a folder holding that name asks "Keep both" (`on_conflict=rename`:
  "a (2).jpg"); a copy over the quota (507) or too big (413) is refused in the suite's sentence. **Attachments**:
  each has Open (Quick Look), Download (iOS's share sheet: Save to Files, AirDrop, another app -- iOS has no Downloads
  folder) and **Save to Drive**; **Save all to Drive** for several; into Settings' **Attachment folder** (default
  "Email Attachments" at the top, made when missing with `drive-mkdir`); an upload replaces a file of the same name,
  so the app numbers them itself ("menu (2).pdf"); big files in parts; then **Open in Drive** switches to the Drive tab
  at that folder. **HTML mail** (mail-read's `html`): shown in a sandboxed web view -- JavaScript off, no storage,
  scripts, forms, frames and event attributes stripped, remote images and styles blocked by the page's own
  Content-Security-Policy until **Load images** (this message) or **Always from <sender>** (kept per account), one-pixel
  and hidden images dropped, `cid:` images fetched by the app (mail-attachment by the part's `content_id`; such parts
  are not listed as files), links handed to the app's link handling (the suite's own in the app, the rest to the
  browser), sized to the width, dark when the device is and the mail sets no colours of its own; "Show as plain text"
  in the message's menu; a cut-short HTML (`html_truncated`) says so; an older suite: the text as before. **Unread**
  asks the suite (`mail-list unseen=1`) where it can, the device's copy filtered otherwise. **Settings > Your space**:
  mail and drive used, the limit, whose limit it is ("Your own limit", "The suite's default limit", "No limit") and a
  bar (the `account` answer's `space`). **A long press on a message**: Add to Notes; Add to Notes and edit (Notes
  opens in the editor on the new note); Create calendar entry (the subject as the title, the sender and the start of
  the text as notes, a date and time found by rules without AI -- "tomorrow 3pm", "31 Dec", "Friday 2 pm", "12/31",
  else the next hour; nothing saved until Save) or, when the suite's calendar AI has a suggestion for that message
  (`calendar-suggestions` matched by `message_id`, else folder and uid), **Edit calendar entry**: the proposal in the
  editor, saved with `save-suggestion` and the fields as edited.
- **0.9.0 (hearthd 0.124.0)**: **archive by swipe, robust**: a swipe right archives (a short swipe shows Archive, a
  tap does it; a full swipe does it at once), a swipe left trashes (in the Trash itself it shows "Delete for good"
  and only a tap does it -- no full swipe, no Undo); each confirmed move says "Archived" / "Moved to
  Trash" with **Undo** over the tab bar (`mail-move` of the `new_uid` back; the row comes back at once and the list
  scrolls to it); a refusal is put back and said in the suite's words (in the list and the bar); a message the suite
  confirmed moved out of a folder never comes back with a late or stale list answer (remembered per folder by UID);
  an account with no Archive folder gets one (`mail-move` makes it; the folder list is read again). **Settings, Mail:
  swipe actions** -- what swipe right and swipe left do: Archive, Trash, Read / unread, Flag or Nothing (right =
  Archive, left = Trash by default; Hearth for Android 0.12.0 has the same choice); Flag/Unflag also on the long
  press. **The images bar** says "Always show images / from <sender>" (Android's words). **The suite's new fields**:
  an attachment is a file unless the suite calls it `inline` with a `content_id` (hearthd 0.124.0 calls a part the
  HTML shows by `cid:` inline even when marked attachment; the app's own `cid:` scan is gone); "Edit calendar entry"
  saves into the calendar picked in the editor (`save-suggestion` `calendar`); a message's suggestion is asked for
  that message alone (`calendar-suggestions` `message_id`, else `uid`+`mailbox`; when a message opens and on the
  long press) instead of the whole list; uploads and Save to Drive ask the suite to number a name already there
  (`on_conflict=rename`, decided at the finish of an upload in parts) -- the app's own numbering stays for an older
  suite. Every new field is sent only to a suite whose ability index lists it.
- **0.10.0 (hearthd 0.126.0)**: **HTML mail the way Roundcube shows it**: remote content (images, styles, fonts,
  media) is blocked until Allow -- an amber bar "To protect your privacy remote content has been blocked." with
  Allow, Allow once and Always allow from <sender>; blocked images keep their size as neutral boxes; tracking
  pixels never load, even after Allow; a WebKit content rule list blocks every remote load until Allow. **Settings,
  Mail: reading**: Remote content Never / From my contacts / From trusted senders (default) / Always, Trusted
  senders, Show messages as HTML / Plain text. Under the sender: Details, Headers, Plain text / HTML. Outside links
  open after a sheet that names the host and takes tracking parameters (utm_*, fbclid, gclid, ...) off. **The
  entire email** (when the suite lists `mail-raw|mail-part|mail-headers`): Headers as received or decoded
  (searchable, Copy), View source with the SHA-256 checked against the suite's `X-Hearth-Sha256` and every MIME
  part, Save as .eml, Forward as attachment. Parity: Hearth for Android 0.14.0.
- **0.10.1**: **iOS 18 no longer ends the app at a tab's second choice** (0.10.0 on an iPhone XR with iOS 18.7:
  the first tap on Mail, the tab open at launch). Every choice of a tab builds it afresh at its root; the new
  identity sat on the tab's own NavigationStack, and iOS 18's UIKit throws "Layout requested for visible
  navigation bar ... when the top item belongs to a different navigation bar" for that (iOS 26 and later do
  not). The identity now sits below a container that stays (`TabPage`); test54 chooses every tab twice. **The
  Face ID / passcode lock is off by default** (Settings, Lock with Face ID turns it on): a new install opens without
  it; an older install keeps the setting its owner chose in Settings, and one that never touched it (the old
  default, on) now opens without it; test75 proves a fresh install. Parity: Hearth for Android 0.14.0 (the same
  major, 0).
- **0.11.0**: **recipient suggestions in To, Cc and Bcc.** As you type, rows come in under the field (name, address,
  a small icon for where it came from; "N suggestions" for VoiceOver); a tap or Return puts the address into the
  field. One `RecipientSuggester` (`HearthKit/Sources/HearthCache/RecipientSuggester.swift`) merges and ranks, by
  address, case aside: the suite's answer -- `mail-recipients` (its address book and the people you wrote to) when
  the suite lists it, else `contacts-list`'s search plus the app's own copy of Sent --, the app's copy of the
  address book, the contacts imported "On this phone only", and, when **Settings, Mail: writing, Suggest from my
  phone's contacts** is on (off by default; iOS asks for the permission only there), the phone's own contacts read
  live (iCloud, Google, Exchange: whatever the phone has). The order: the address or the name starting with the
  text, then starred, then how often x how lately you wrote to them, then the phone-only ones; never the account's
  own address, masked addresses or aliases, nor one already in the fields. Only the typed text goes to the suite
  (150 ms after the last key, a stale question cancelled, each answer kept in memory for the session); the phone's
  contacts are matched on the phone and never sent, logged or put in a query; offline, the device's sources only.
  test76 (the made-up suite) and test77 (no suite) prove it on iOS 18.6 and 27.3. Parity: Hearth for Android
  0.15.0 (the same major, 0). (0.12.0 replaced the phone sources: below.)
- **0.12.0** (Gardner: the suggestions showed nothing while his Hearth address book was empty): **Import my phone's
  contacts into Hearth** (Contacts: the menu and a row at the end of the list). iOS asks for the permission only
  then; the accounts the phone holds (iCloud, Google, Exchange, the phone itself; `CNContainer`) are chosen, then a
  preview with the count and every contact ticked (searchable; untick to leave one out), and only its Upload button
  sends anything: "These contacts will be stored on your Hearth server in your address book." vCards go to
  `contacts-import` 100 at a time with a progress bar and Stop; each card's UID is made from the phone's identifier
  (`ios-` + SHA-256), and a ledger on the device (UID -> what was sent, as a hash) makes the next import send only the
  new cards and update the changed ones (`contacts-update`; one deleted for good on the suite goes in again). A stop
  or an interruption goes on where it stopped; iOS is asked for background time to finish. Photos are off unless
  "Include photos" is on. **The "On this phone only" list is retired**: its cards are offered once ("Review and
  upload", through the same preview, or "Remove them from the app"), then the app's copy is removed either way.
  **Suggestions come only from the suite**: `mail-recipients` (its `favorite` read as starred), else contacts-list's
  search plus the copy of Sent, and the app's copy of the Hearth address book; the phone-contact sources and the
  "Suggest from my phone's contacts" switch of 0.11.0 are gone; the suite's answers are kept a minute at most and
  dropped after an import. **Address lines read leniently** (`HearthKit/Sources/HearthAPI/AddressList.swift`): a
  pasted Outlook list (`Gardner, Jeff <a@b.org>; Other, Ann <c@d.org>`), quoted names with commas, `<address>`
  alone, (comments), RFC 2047 names, `mailto:`, the same address once; the compose sends plain addresses, says under
  a line what in it is not an address and keeps Send off until it is fixed; an outbox message the suite refused as
  "not an address" (an older version's `Name <address>` entry) is read again and sent once more; a message shows
  its To and Cc by person (`to_list`/`cc_list` when the suite sends them, else read here), a name with a comma
  whole. test76-80 on iOS 18.6 and 27.3. Parity: Hearth for Android 0.16.0 (the same major, 0).
- **0.13.0: Hearth Chat** (the Chat tab, **alpha**; `docs/chat.md`): end-to-end encrypted conversations (MLS) with
  people of the same realm, one to one or groups of up to 50, through **hearth-chat-core** (Rust, OpenMLS; the web
  client's and hearth-cli's library; public at https://github.com/permittivity2/hearth-chat-core) linked as a Swift
  package that is not committed here (downloaded from the core's GitHub release by `tools/fetch-chat-core.sh`, pinned
  by sha256 in `tools/chat-core.pin`). The realm stores only ciphertext. On the
  phone every message, name, reaction and the search index sit in the core's encrypted store under a data key wrapped
  by Argon2id(**the Hearth passcode**) mixed with a secret kept in the Keychain (this device only) and encrypted to a
  **Secure Enclave** key; the store is out of backups and `complete`-protected. The passcode is set at first use: a
  PIN (6+), a passphrase (12+) or **the animal grid** (7 to 10 of 24 animals in order, shuffled every time, drawn like
  the web client's); chat asks for it every open (default), once a day or once a week, **always after a restart**
  (the boot id), with growing delays after wrong ones, an optional erase after 5/10/20, Lock now, a three-step change.
  Requests (accept, decline, block), threads with replies and reactions, new chats and groups by exact address
  (suggestions from the Hearth address book), rename/add/take out/leave, safety numbers with a QR code and the verified
  mark, who may start a chat with me, the account's chat devices, forget chat here. Live by a WebSocket at
  `chat.<bd>/api/live` with the web client's rule for dropped connections (60 s watchdog, backoff 1..60 s with
  jitter, reconnect at once on a network change or the way back to the foreground, the long poll as fallback); in
  the background nothing is decrypted: a count without an ack and one notification "New message" (no sender, no
  text), only when turned on. The alpha notice on every chat screen. test81-83 (offline, with two real core devices
  in a relay in memory) on iOS 18.6 and 27.3; test85-89 live on mailmasker.dev. **Core 0.1.1** (setting chat up
  again): after a new identity the app removes the account's old chat devices from the relay (tried again at the next
  start if that fails); other people's old devices are left out of new chats ("... has an old device that was left
  out") and a conversation's About offers Remove old devices (test90).
- **0.13.1** (hearth-chat-core 0.1.2, hearthd 0.144.0; `docs/chat.md`): the daily/weekly unlock's session secret in
  the Keychain (this device only, same boot, until the window ends), a rollback floor (an older store copy is refused
  as changed outside the app), another copy of a conversation offered by a Welcome waits for "Replace it / Keep mine",
  Remove old devices fetches the lists first; a new chat identity on an account with a second factor asks for a code,
  without one it is limited to once an hour; the relay's 429s say how long to wait, a 413 that the message is too
  large. Parity: Android has no chat yet
  (its M2 build is planned; both major 0).
- **0.14.0** (chat release 1, hearth-chat-core 0.2.0, hearthd 0.147.0; `docs/chat.md` "0.14.0"): strict setup -- Hearth
  makes the passcode (four words from the core's generator), the person saves them (Save to password manager, Print
  recovery sheet with a QR), types them once, and chat is ready; PIN, passphrase and 7-9 animals are gone from the UI
  (ten animals only behind "More options"). The chat is reset once for every account that had chat in the alpha: a store
  from before this version, a relay epoch above the phone's, a 409 `chat_reset_required`, or a relay with no identity for
  a phone that thinks it is set up erase the store and the phone's own secret and lead into the setup ("Chat has been
  reset. Set it up again."). `setup_epoch` is sent when a device is added. No "Change the passcode" any more. Parity:
  Android ships the same release; both major 0.
- **0.15.0**: **chat on the device key, and the Entry Code** (hearth-chat-core 0.3.0, hearthd 0.148.0; parity: Hearth for
  Android 0.20.0, the same major, 0). Chat opens with this phone's own key (Keychain, sealed to the Secure Enclave where
  there is one) and **nothing is typed**: first use is one sentence ("Only the people in a chat can read it. Not even
  <realm name>.") and one button; the four words, the chat passcode, the unlock window, the wipe and the chat lock screen are
  gone (the words and the recovery sheet are kept, unwired, for the optional "<realm name> Vault" later); chat is reset, with
  one button, when the relay's epoch moved, the store is an alpha one or its key is lost (`docs/chat.md`). **The Entry Code**
  (phones only, optional, `docs/entry-code.md`) replaces the Face ID lock: 4 to 32 characters, or 4 to 10 pictures from 24
  animals, 24 cars and things that go, or 24 foods; asked after a cold start, after the entry timeout (the realm's 15
  minutes by default, the person's own up to 28 days, typed as `2d4h5m`) and after a long press on the title; wrong tries wait
  10 minutes, then longer, up to 100 years; **Forgot it?** signs in again and chooses a new code; the app switcher's picture
  is blank and notifications say only "New mail" while it asks; the code goes with the last account. The Face ID switch and
  its usage string are removed.
- **The connect link** `https://account.<bd>/app/connect?u=<email>` and `hearth://connect?bd=<bd>&u=<email>` fill
  the suite and the address; the address goes to the login as `login_hint`. The QR scanner (VisionKit) reads the
  same link. Typing the base domain works too. See `docs/connect-link.md`.
- **The ability index** `GET /api/v1` is fetched at sign-in and kept: the tabs follow what the suite lists (Chat
  is always there: chat where the suite lists its relay, `chat-changes`, else a page saying when it comes; the invite box shows when `invites` and `invite-send` are listed), the attach button shows when `mail-send` lists `file`, uploads over 64 MB go
  in parts when `drive-upload-start|part|finish` are listed, drafts when `mail-drafts` is. Every error on screen is
  the API's own sentence.
- **On the device**: SwiftData keeps each list's last answer (folders, a folder's newest headers, a message once
  read, the notes and a note's body, every drive folder visited) and the outbox; every list says how old its copy is.
  `docs/offline-and-background.md`.
- **No dependencies.** The OAuth client is ~300 lines of our own (`HearthKit/Sources/HearthAuth`), not AppAuth:
  `ASWebAuthenticationSession` does the browser half, and the rest is three HTTP calls. No analytics, no crash
  reporting, no tracking.

More in `docs/architecture.md`.

## Building and running in the Simulator
Requirements: a Mac with Xcode 26 or newer (made with Xcode 27.3) and an iOS Simulator runtime, and **the chat core**
(0.13.0): hearth-chat-core's Swift package is not committed here -- `tools/fetch-chat-core.sh [DIR]` puts it in
`Packages/HearthChat`, downloaded over https from the core's public GitHub release (or taken from DIR), checked against
`tools/chat-core.pin`; without it the build stops at `import HearthChat` (`docs/chat.md`).

```sh
tools/fetch-chat-core.sh                 # the chat core from its public release, sha256-checked
open Hearth.xcodeproj                    # then Run on an iPhone or iPad simulator
# or from a terminal:
xcodebuild -project Hearth.xcodeproj -scheme Hearth \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' -derivedDataPath build build
xcrun simctl install booted build/Build/Products/Debug-iphonesimulator/Hearth.app
xcrun simctl launch booted com.silverliningsllc.hearth
xcrun simctl openurl booted 'hearth://connect?bd=example.org&u=you%40example.org'   # the connect link
```

`project.yml` is the source of the project (XcodeGen 2.49, MIT: `xcodegen generate`); the generated
`Hearth.xcodeproj` is committed so Xcode opens the repository without it.

**Tests.** `cd HearthKit && swift test` runs the core's unit tests on the Mac itself (Swift Testing: the client
against a `URLProtocol` stub, the sign-in's discovery, registration, exchange and refresh, PKCE against RFC 7636's
own example, the Keychain wrapper's in-memory twin, the SwiftData copy and the outbox). The scheme's test action runs
them again on the Simulator with the UI tests (XCUITest). The UI tests that need a live suite run only when told
which, with the password in a file that only the test reads:

```sh
HEARTH_DOMAIN=example.org HEARTH_USER=you@example.org HEARTH_PASS_FILE=$HOME/.hearth-test.pass \
HEARTH_SHOTS_DIR=$HOME/shots tools/run-tests.sh 'platform=iOS Simulator,name=iPhone 18 Pro'
```

They drive the real sign-in (iOS's consent alert in Springboard, the login page and the consent page in the web
sheet), send a mail to the account itself and read it, search, write and read a note, make a drive folder and open
an image and a PDF in Quick Look, show the outbox and the copy while offline (`-HearthSimulateOffline`), the
notification of a new mail and the lock. `tools/run-tests.sh` filters the password out of the output and deletes
the result bundle. CI (`.github/workflows/ios.yml`) runs the unit tests and the offline UI test on a hosted macOS
runner.

**iOS 18 (the oldest iOS the app meets: Gardner's iPhone XR).** The newer Simulators hide some iOS 18 behaviour --
0.10.0 crashed on iOS 18 at the second choice of any tab and never on iOS 26 -- so the offline UI tests run on an
iOS 18 Simulator too. Once per Mac: the iOS 18.6 Simulator runtime (Xcode, Settings, Components, or
`xcodebuild -downloadPlatform iOS -buildVersion 18.6`), then a device of a model that runs it:

```sh
xcrun simctl create "iPhone XR (ios18)" com.apple.CoreSimulator.SimDeviceType.iPhone-XR com.apple.CoreSimulator.SimRuntime.iOS-18-6
tools/run-tests.sh 'platform=iOS Simulator,name=iPhone XR (ios18)' \
  -only-testing:HearthKitTests -only-testing:HearthUITests/HearthUITests/test54_tabsChosenAgainOffline   # or CI's list
```

What iOS 18 does differently, as the tests know it: a plain list's section header is reported in capitals
("FAVORITES", "1,604 IDENTITIES": `waitLabel` and test30 compare without case); the links inside a message's text are
drawn and open on a tap but are not link elements to XCUITest, so test42 checks the footer's links from iOS 26 on;
a tab's NavigationStack must never get a new identity (`TabPage`). On 2026-12-30 the whole offline list (21 UI tests
and the 152 unit tests) passed on iOS 18.6 (iPhone XR) and the changed tests on iOS 27.3.

## Forking
`Config/Hearth.xcconfig` holds the knobs (`docs/forking.md`):

| key | stock | what |
|---|---|---|
| `HEARTH_APP_NAME` | `Hearth` | the name under the icon and on the consent pages |
| `HEARTH_BUNDLE_ID` | `com.silverliningsllc.hearth` | the bundle id and the OAuth redirect scheme -- change it |
| `HEARTH_DEFAULT_BASE_DOMAIN` | empty | the suite offered first on the onboarding screen |
| `HEARTH_ACCENT` | `#4a5d6e` | the accent colour |
| `HEARTH_SOURCE_URL` | this repository | where About points, and the `client_uri` the app registers |

## What is proven, and what is not
Proven on macmini001's Simulators (iPhone 18 Pro and iPad Pro 11-inch, iOS 27.3) against a live suite
(mailmasker.dev, hearthd 0.111.1): the registration, the **real sign-in** through iOS's consent alert, the login page
and the suite's consent page, the callback, the lists, sending and reading mail, notes, drive folders, Quick Look of
an image and a PDF, the offline copy and the outbox sending after it, the local notification of a new mail (raised
by the foreground check), the lock's system prompt. 0.2.0 (both Simulators, `test10`-`test14`): a message opened and left is read at once with the
Mail badge one less (iPhone: 16 to 15 read from the tab), swipe right shows "Archive?" and only its tap archives,
the row gone within two seconds, Select with Read, Unread, Archive and Delete (and a refresh after the delete does
not bring them back), Light and Dark, the share sheet with a drive link and with a note's text, the Search tab
opening a note, and both sign-in sheets (`HEARTH_SIGNIN_MODE=private|safari`).

Not provable without an iPhone, and so **not proven**: the Secure Enclave sealing of chat's device key (the Simulator has none), the app switcher's blank picture and the locked notifications on a real device (the logic is tested, the system's snapshot is not read), the
**background refresh** (`BGAppRefreshTask` runs when iOS decides; the Simulator does not schedule it on its own),
the Keychain after a reboot and before the first unlock, the camera (the QR scanner is coded with VisionKit's
`DataScannerViewController` but the Simulator has no camera: the connect link is opened with `simctl openurl`
instead), Photos and Files pickers with real libraries, an upload of more than 64 MB on a phone network, push,
and the note editor against the on-screen keyboard: the Simulators here type through a simulated hardware keyboard,
so the software keyboard never rises (the editor ends at the bottom of the safe area, measured; SwiftUI's keyboard
avoidance is left on and a keyboard Done button is there).

## Decisions
Made where the plan left it open (`tracker/open/2026-12-19_feature_apple-app/plan.md` in the Hearth project):

- **A hand-rolled OAuth client, not AppAuth-iOS**: fewer moving parts; `ASWebAuthenticationSession` already does the
  RFC 8252 browser half; the rest is tested against a stub.
- **The sign-in sheet is private by default** (0.2.0; 0.1.0 shared Safari's cookies). Proven in the Simulator as a
  plain account: shared with Safari, iOS's alert came every time (on top of the app, the frontmost window, never
  behind it), the first sign-in asked the password and the consent page, a second one asked neither (Safari's
  session at the login); private, no alert, the password asked, the consent page not (the suite remembers the app).
  The alert confused people and the private sheet asks the password once per install, so private wins; the setting
  keeps the other for someone whose suite asks a second factor and who keeps Safari trusted. `-HearthSignInMode
  private|safari` sets it for one launch (the tests).
- **A client the suite removed is registered again**: the login answers "Unknown OAuth client." inside the sheet,
  which the app cannot read, so closing the sheet without an answer (or a refused refresh) forgets the stored client
  id and the next Sign in registers afresh (found on the iPad Simulator after its 0.1.0 client was removed).
- **Mail changes show at once** (`HearthCache/MailState.swift`): read/unread, archive, move and delete change the
  list, the folder's counts, the tab's badge and the app icon's badge (when notifications are allowed) before the
  suite answers, one call per message; a refusal puts the message back and says so over the list; a page the suite
  answers meanwhile is merged with the changes still in flight. Archive is the folder whose role is archive, else
  `Archive` (mail-move makes it).
- **A note has no share link in the API** (no notes-share ability; drive-share is the only link the API makes), so a
  note's share button hands its text to the share sheet. A Share Extension (receiving files from other apps) is not
  built: it needs an app group and a shared Keychain, so a signing team.
- **Several accounts share one store, scoped by key** rather than one SwiftData store per account: one container,
  one migration path, and a detach is a delete by prefix. The account's id is a UUID the app makes (not the address:
  an address may change and a suite may be attached twice by mistake -- the same suite and address signed in again
  replaces the tokens of the account already there). A switch builds the tabs afresh (`MainView.id`), and every mail
  change works on the account that was on screen when it began, so a late answer never lands in another account.
  On an iPhone the control sits beside the folder button, its width measured against the room Select and Write
  leave (a label that grows after the first layout pushes them into an overflow menu that stays); in the iPad's split
  view the list column is too narrow for that, so the control heads the list. `-HearthDemoAccounts` (with
  `-HearthSimulateOffline`) seeds two made-up accounts for the UI tests and screenshots.
- **Modules**: `HearthKit` is a local Swift package with three libraries -- `HearthAPI`, `HearthAuth`, `HearthCache` --
  holding everything testable. The plan's `HearthUI`, `HearthMail`, `HearthDrive`, `HearthNotes` and `HearthChat`
  are folders of the app target (`App/Sources/Common|Mail|Drive|Notes|Chat`), not packages: views need no public
  API between them, and splitting them later is mechanical.
- **The copy is JSON per list** (one SwiftData model `CachedList` keyed by list, plus `OutboxMessage`), not a model
  per API type: the API's answers are the schema, so a new field needs no migration.
- **XcodeGen with the generated project committed.**
- **Notifications are opt-in** (Settings, "Notify me of new mail"), so the system's permission alert comes when the
  person asks for it, not at the first launch.
- **The iPhone's mail is a stack** (INBOX first, the folders in a menu); the iPad's is a three-column split view.
  On iOS 18+ the iPad's tab bar becomes a sidebar.
- **The lock** is the optional Entry Code since 0.15.0 (`docs/entry-code.md`): nothing else opens the app, not Face ID. The
  Face ID / passcode lock of 0.10.1-0.14.0 is gone.
- **A forward** carries the text, not the original's attachments (save them and attach them). A draft holds text
  only (the API's rule).
- Strings are SwiftUI's localizable literals and `String(localized:)`, with `Localizable.xcstrings` (English) as
  the catalogue.

## Layout
```
App/Sources/          the app: AppModel (state, sign-in, outbox, poll, lock), onboarding + QR, mail (MailStore: the
                      changes shown at once), drive, notes, search, chat stub, settings, the skin (Common/)
HearthKit/            Swift package: HearthAPI (client, models, index, multipart, chunked uploads),
                      HearthAuth (discovery, registration, PKCE, token endpoint, Keychain, session, connect link,
                      the web sheet), HearthCache (SwiftData copy, outbox, the poll's logic, MailState, Appearance); Tests/
UITests/              XCUITest, incl. the real sign-in
Config/Hearth.xcconfig the brand
project.yml           XcodeGen
tools/run-tests.sh    the test run with the password filtered out
docs/                 architecture, the connect link, forking, offline and background
```
