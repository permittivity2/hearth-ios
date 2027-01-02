# Hearth Chat in the app (0.13.0)

The Chat tab is Hearth Chat: end-to-end encrypted conversations (MLS, RFC 9420) with people of the same realm, one to
one or in groups of up to 50. All the crypto is **hearth-chat-core** (Rust, OpenMLS), the library the web client and
hearth-cli use too, linked into the app as a Swift package (`import HearthChat`). The realm only stores and forwards
ciphertext (`docs/chat.md` in the hearth repository: "The promise"). The app talks to the realm's chat relay through
the API door, `api.<bd>/api/v1/chat/...`, with its own sign-in token, and holds a WebSocket to
`wss://chat.<bd>/api/live` while chat is open.

> Hearth Chat is alpha software. Use it at your own risk: messages can be lost, and it can change or break without notice.

(The core's `alphaNotice()`, the same constant as the web client's and hearth-cli's, on every chat screen, with "What
does alpha mean?" opening the web client's page, word for word: `AlphaPage` in HearthChatKit.)

## Building: fetching the core

The core is public (https://github.com/permittivity2/hearth-chat-core, Apache-2.0 OR MIT). Its Swift package is
downloaded from the core's GitHub release onto each build machine and never committed (`.gitignore`: `Packages/`):

```sh
tools/fetch-chat-core.sh            # from the public release (url= in the pin), or: tools/fetch-chat-core.sh DIR
xcodegen generate                   # project.yml names the local package Packages/HearthChat
```

`tools/chat-core.pin` pins the release (0.3.0, hearth-chat-v0.3.0, CI run 53234598807): the sha256 of `HearthChat-swiftpm-0.3.0.zip`, the
XCFramework zip's SwiftPM checksum, both static libraries and the generated bindings; the script checks every one and
refuses a mismatch. `url=` in the pin is the release's download address
(`https://github.com/permittivity2/hearth-chat-core/releases/download/hearth-chat-v0.3.0`, https only;
`HEARTH_CHAT_CORE_URL` overrides it); a local directory (`DIR` or `HEARTH_CHAT_CORE_DIR`) stands in for the download on
a machine without the network. CI fetches the same way.

## 0.15.0: chat on the device key (hearth-chat-core 0.3.0, hearthd 0.148.0) -- read this first

**Nothing is typed to open chat any more.** No four words, no passcode, no animals to pick, no unlock window, no wipe-after,
no chat lock screen, no "Lock now" button. What the rest of this page says about the passcode, the words, the lock and the
unlock window is **superseded by this section** (the older sections stay as history; `StrictSetup` and the recovery sheet
are kept, built and unwired, in `App/Sources/Vault/` for the optional Vault's enrolment later).

- **The device key** (`ChatDeviceKey`): 32 random bytes from the core's `generateDeviceKey()`, made once per account at the
  first use of chat, kept in a Keychain item `WhenUnlockedThisDeviceOnly` (this device, never synchronised, never in a
  backup), **sealed to a Secure Enclave P-256 key** where the phone has one (the same ECIES as the old device secret). The
  store is created with `createWithDeviceKey` and opened with `openWithDeviceKey`; the bytes are overwritten after each call.
  The Simulator has no enclave: the item holds the bytes unsealed (Chat settings say which).
- **First use** (`ChatSetupView`): a title "Private chat", one sentence -- "Only the people in a chat can read it. Not even
  <realm name>." (`realm_name` of the account answer, else the realm's domain) -- and one button, **Set up chat**. The account
  that already has chat elsewhere still sees its warning and its box to tick. After the button chat is open: no "Chat is
  ready" step.
- **Opening**: `ChatModel.start` asks the engine (`openStore`): no store = first use; the store opens by itself with the key.
  Going to the background, and the Entry Code being asked (timeout, cold start, hidden lock), **close the store in memory**
  (`closeStore`, the keys zeroed, the file stays); coming back opens it again with nothing typed -- unless the Entry Code is
  being asked: while it is, chat opens nothing (`entry.locked`), and the right code opens it.
- **Reset** (copy deck 9.5, "Chat has been reset. Set it up again." and one button): every reason that the store cannot be
  opened and never will be -- a greater `reset_epoch` (hearthd 0.148.0's epoch 2), a 409 `chat_reset_required`, no identity on
  the relay, a store of the words-locked alpha (`format() == .old`, or an epoch never recorded), a key that is lost
  (`ChatDeviceKey.Gone`) or another one (`WrongDeviceKey`), a file changed outside the app (`Storage`) -- erases the store
  AND the key AND the enclave key AND the hint AND the recorded epoch (and whatever the words-locked alpha left in the
  Keychain: `LegacyChatItems`). `setup_epoch` is sent in `POST /devices` as before (the server requires it).
- **Settings > Chat** lost every lock item (window, wipe-after, Save the lock setting, the passcode's words); it keeps who may
  start a chat, message requests, notifications, this account's devices, **Forget chat on this phone** and **Start again**
  (forget and a new device at once, nothing typed).
- **Removed**: the core's lock API is no longer linked: `DeviceSecret`, `BootIdProvider`, `SessionKeys`, `RollbackFloor`, the
  cached unlock, the rollback floor (the core 0.3.0 has none: a test that put an older store copy back, test97, is gone), the
  passcode input and animal-grid screens of chat, the tamper and unreadable screens (both are a reset now).
- The app's own gate is the **Entry Code** (`docs/entry-code.md`): optional, phones only, and it is not chat's key.

## The code

| Where | What |
|---|---|
| `HearthKit/Sources/HearthChatKit` | chat's logic in plain Swift, tested on any Mac with `swift test`: the relay calls (`ChatTransport` over the API client), the sync loop (`ChatSync`: page, the lists the core asks for, the store written, then the ack), the locked background check (`LockedCheck`), the live connection's rule (`LivePolicy`, `LiveConnection`), the passcode screens' steps (`PasscodeSetup`, `AnimalPicks`), the device's records (`ChatNS`, `StoredMessage`, ...), the alpha page's words |
| `App/Sources/Chat/ChatEngine.swift` | one device of the account on this phone around the core's `ChatClient` (MLS) and `ChatStore` (the encrypted store): first use, the lock, ingesting pages into records, sending, groups, requests, safety numbers, settings -- the twin of the web client's `engine.js`, same records, same words |
| `App/Sources/Chat/ChatPlatform.swift` | the phone's key for the store: `ChatDeviceKey` (0.15.0; the older `EnclaveSecret` / `AppleBootId` of the sections below are gone), the store's folder, the background hint, the recorded epoch, the pending removals |
| `App/Sources/Chat/ChatModel.swift` | the screens' state per account, the WebSocket |
| `App/Sources/Chat/*View*.swift` | the screens; `AnimalIcons.swift` draws the 24 animals from `App/Resources/Chat/animals.json` |
| `App/Sources/Accounts/DemoChat.swift` | `-HearthDemoChat`: the relay in memory (a port of the core's relay model) with Bob and Cat, two real core devices in the app's process, for the UI tests |

The core's calls block (Argon2id at unlock about a quarter of a second): the engine is no main-actor type, every call
runs on the concurrency pool, and one operation at a time (`ChatGate`) -- a long poll is held outside the gate, its
page taken in under it, so 25 seconds of waiting never stop a send.

## Encrypted at rest, on top of iOS's own

> Superseded by 0.15.0 (above): the data key is wrapped by the device key, not by Argon2id(passcode).

- **The store** (`Application Support/chat/<account>.store`): every record -- the MLS state, the cursor, the
  conversations' names and previews, every message, reactions, verified marks, the search index -- encrypted by the
  core (XChaCha20-Poly1305) under a data key wrapped by **Argon2id(the Hearth passcode) mixed with the device secret**.
  The folder is excluded from backups (`isExcludedFromBackup`) and its files are `FileProtectionType.complete`.
- **The device secret** (`EnclaveSecret`): 32 random bytes per account, kept in a Keychain item
  `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`, never synchronised, **encrypted to a Secure Enclave P-256 key**
  (ECIES, `eciesEncryptionCofactorVariableIVX963SHA256AESGCM`, the key `.privateKeyUsage`, no user presence); `mix`
  decrypts it inside the call, answers HMAC-SHA-256 with CryptoKit and overwrites the plain bytes. The Simulator has no
  enclave: there the item holds the 32 bytes unencrypted (same accessibility), and Chat settings say so ("Encrypted on
  this phone: with the Keychain (no Secure Enclave here)").
- **The boot id** (`AppleBootId`): `kern.bootsessionuuid` (else `kern.boottime`). A daily or weekly unlock is bound to
  it, so the first open after a restart always asks for the passcode. In the Simulator those values are the Mac's, so
  the Simulator's own launchd (its pid and start time) is added: a reboot of the Simulator counts as a restart.
- **The background hint** (`ChatHintStore`): the device id and the last cursor, in a Keychain item
  `AfterFirstUnlockThisDeviceOnly` -- metadata the relay holds anyway, no text -- so the background check can count
  what waits without opening the store.

## The lock (Gardner's rules)

> Superseded by 0.15.0 (above): chat has no lock of its own; the Entry Code is the app's gate.

- **The Hearth passcode** is set at first use (it cannot be skipped): a PIN of 6 digits or more, a passphrase of 12
  characters or more, or the **animal grid**: 7 to 10 of 24 animals in order, no repeats (the core's
  `passcodeRules()`), the grid shuffled every time it shows and again when the app comes back to the foreground; a
  picked tile is marked, the order is never shown. Each animal has its own ground colour and its name under it (its
  spoken name for VoiceOver); the look-alikes carry an object of their own (gerbil a seed, hamster a wheel, marmot a
  rock and a mountain, raccoon a mask and ringed tail, badger a shovel, black bear a honey pot), the butterfly blue
  wings. The strength line is the core's estimate; the warning about forgetting is plain and must be ticked.
- **When chat asks again**: every open (the default), once a day, or once a week -- and always after the phone
  restarted. Leaving the foreground locks the store (the keys in memory overwritten); within a daily/weekly window and
  the same boot it reopens without the passcode. **Lock now** forgets the cached unlock too (the core's `lockHard`).
- Wrong passcodes: the fifth and later wait longer and longer (shown as "Try again in 30 seconds"); **erase after
  5/10/20** is off by default; an erased store also removes this phone from the account's chat devices.
- **Change the passcode** in three steps (current, new, new again); the messages are not re-encrypted, only the key
  that opens them is wrapped again.
- Chat's lock is its own: the app's Face ID lock (Settings, off by default) is separate and does not open chat. Face
  ID for chat was not added (it would need the passcode or a key behind a biometric prompt: not cheap and safe yet).

## Setting chat up again (hearth-chat-core 0.1.1)

A reinstall, a reset phone or "Forget chat on this phone" followed by setting chat up again makes a **new chat
identity**, and the relay still holds the account's old devices. The core's rules, as the app follows them:

- **Right after the new identity is published** (`chat-identity-set`): `GET /chat/devices` -> the answer as it comes
  (`{"devices": [...]}`) to `staleOwnDevices(devicesJson:)` -> `DELETE /chat/devices/{id}` for each id it names
  (`StaleCleanup` in HearthChatKit; never this device). A failure leaves `ChatMe.staleCleaned` unset and the next start
  tries again. The first-use screen says so when the account had chat already: **your other chat devices are
  removed** (set chat up there again to use them), and the people you chat with see your safety number change.
- **Other people's old devices**: a new conversation or an add leaves out devices their account's signed list no
  longer names (`CreatedConversation.skippedDevices`, the add body's `skipped_devices`); the thread says
  "<address> has an old device that was left out." An account with no current device at all is refused by the core
  ("<address> has not set chat up again on any current device."); an account whose safety number changed and was not
  accepted: "accept the new safety number first".
- **In a conversation** the people are `Conversation.members` (the member view: stale and untrusted devices left out);
  when `staleDevices` is not empty, the conversation's About offers **Remove old devices** (`removeStale(groupId:)`,
  posted like any commit). Opening About asks the people's device lists again, so a changed safety number shows.

## First use, forgetting, a reinstall (review 4, 2026-12-31)

- **Is chat already set up on this account?** `chat-identity` of the account's own address has three answers: yes, no
  (a 404 only), or **unknown** (no network, a 5xx, anything else). Unknown blocks first use ("Could not check whether
  chat is already set up on this account: try again.", Set up off, "Check again"), and the engine asks again inside
  `create` itself: an identity the account has elsewhere is replaced only when the person ticked "I understand: start
  a new chat identity here" -- the words the Android app uses, including that the other chat devices are removed.
- **Forget chat on this phone** erases here at once; the device's removal (`chat-device-remove`) is sent then, and when
  the realm cannot be reached it is kept as a **pending removal** (`PendingRemovalStore`: device id, account, realm,
  in a Keychain item of its own, outside the erased store) and tried again at each start, when Chat opens, on the way
  back to the foreground, when the network comes back and in the background check, until the realm answers (removed,
  or unknown to it). The dialog says so ("at once, or as soon as the realm can be reached"); the first-use screen
  shows while one waits. An erase after wrong passcodes does the same.
- **A reinstall**: iOS keeps an app's Keychain items after the app is deleted, but not its store. So when a store is
  created, the hint an earlier install left is turned into a pending removal of its device and dropped, the old secret
  is erased and a **fresh** one made (`EnclaveSecret` makes a secret only inside `create`).
- **A store whose key is gone** (the app restored from a backup onto this phone or another, the Keychain reset): the
  secret is never silently made anew; the core answers `Platform` ("this phone's key for chat is gone"), which counts
  no wrong passcode, and chat says "Chat on this phone cannot be opened" with **Set chat up again** (the file goes, its
  device as a pending removal).
- **The device's name** sent to the realm and the people (`chat-device-add`, the signed device list) is "iPhone" or
  "iPad" unless the person types another at first use -- never the model.
- **Test hooks** (`-HearthResetState`, `-HearthDemo...`, `-HearthLock ...`) are read through `TestHooks.arguments`,
  which is empty in a Release build: the UI tests and the phone builds are Debug; a Release build compiles and sees
  none.

## 0.14.0: chat release 1 -- the strict setup and the reset (hearth-chat-core 0.2.0, hearthd 0.147.0)

> Superseded by 0.15.0 (above) except the reset's rules, which are kept.

- **The passcode is four words Hearth generates** (`generatePasscodeWords()`: the OS's random source, a 7,772-word list,
  51.7 bits; Argon2id 256 MiB for a new store). The person never invents one. Three steps (`StrictSetup` in HearthChatKit
  holds the state, `ChatStrictViews.swift` the screens; copy deck `setup-copy.md` 9.1): **Your chat key** (the words large,
  numbered, one tap to hide or show; Save to password manager; Print recovery sheet; **I saved them** pinned above the tab
  bar), **Type them once** (any case, spaces or hyphens; the core's `normalizePasscodeWords` makes them canonical; a
  mismatch says "Those are not the same words. Look again." and never which word), **Chat is ready**. The name of the phone,
  when to ask (every open / daily / weekly, Face ID off by default, unchanged) and the wipe after wrong words are under
  "Options for this phone" on step 2. **The words are kept nowhere**: they live in the setup view's state; not in Notes,
  not on the realm, not in a backup, not in the Keychain. Unlocking types the words (a secure field with the password
  content type, so the password manager's AutoFill can fill them).
- **Save to password manager**: iOS has no call that adds an entry to the Passwords app (AutoFill saves only what a sign-in
  form submits), so the button copies the words to the clipboard for this phone only (`localOnly`, gone after two
  minutes), says so, and opens the Passwords app (`passwords://`) where the person pastes them into a new entry.
  Not verified on a device (the Simulator has no Passwords app).
- **Print recovery sheet**: the core's `recoverySheet(words, address, date)` content -- title, the four words, the QR of
  `hearth-words:v1:word-word-word-word` (CoreImage `CIQRCodeGenerator`, level M), the warning, "Made on <date> for
  <address>" -- drawn to a one-page PDF in memory (`UIGraphicsPDFRenderer`) and handed to the system's print sheet
  (`UIPrintInteractionController`; its share button saves a PDF). The app writes no file of it.
- **More options** on step 1: ten animals instead of words (the grid, picked twice in order). No other choice of kind: the
  PIN, the passphrase and 7-9 animals are not offered. **No "Change the passcode"**: the words are Hearth's; new ones mean
  forgetting chat on this phone and setting it up again. "Lost your four words?" on the lock says the deck's sentence and
  offers **Start again** (erases this phone's chat).
- **The reset** (copy deck 9.5; hearthd 0.147.0's `chat/004` wipes every account's chat setup once): the phone records the
  relay's `reset_epoch` beside the store (`ChatEpochStore`, Keychain item `<bundle>.chat-epoch`, 0 for a realm that has none)
  and sends it as `setup_epoch` when the device is added (`GET /devices` first to read it). It erases everything of chat
  and shows **Chat has been reset. Set it up again. [Set up chat]** when (a) a store exists with no recorded epoch (made by
  a version before this one), (b) any answer's `reset_epoch` is above the recorded one (`ResetWatchingTransport` around
  every relay call), (c) any call answers 409 `chat_reset_required`, or (d) the relay has no identity for the account
  while this phone published one. Errors that say nothing (offline, 5xx) reset nothing; a phone in the middle of setup
  (no epoch yet) is never reset by the relay's words. **What is erased**: the core's `wipeLocalChatStore(path:)` (the
  store file, any format) AND the Keychain items the core cannot reach -- the device secret and its enclave key, the
  unlock's session secret, the rollback floor, the hint, the recorded epoch. A pending device removal is queued only when
  the phone found an old store by itself (the relay may still list that device); a 409 on a removal counts as done.
  Debug builds show the probe line of what is left (`-HearthDemoChatProbe`); test101-103 assert all six are gone.

## 0.13.1: hearth-chat-core 0.1.2 and hearthd 0.144.0

- **The unlock window's session secret** (`KeychainSessionKeys`, the core's `SessionKeys`): since 0.1.2 a daily or
  weekly unlock no longer opens from the store file and the device secret alone; the core keeps a random session secret
  apart, and the app puts it in a Keychain item per account (service `<bundle>.chat-session`, account
  `<account>|<name>`), `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`, holding JSON `{boot, expires, secret}`. `get`
  answers it only on the same boot (`AppleBootId`) and before `expires` = the time it was written + the core's `ttlMs`
  (the window); otherwise it deletes the item and answers nothing. Lock now, a new window, Forget and a new store
  remove it. So the window outlives the app's process being ended by iOS, and never a restart or its own end.
- **The rollback floor** (`KeychainRollbackFloor`): the highest store generation seen, per account, in the Keychain
  (after first unlock, this device only); an older store file (a restored backup, a copy put back) is refused as
  "changed outside the app" -- a screen says so plainly ("Chat on this phone was changed outside the app", no wrong
  passcode counted, Set chat up again). Reset whenever the store is erased or made anew.
- **`setCounterKey`** is for an app whose every `mix` needs a biometric prompt: this one's `EnclaveSecret` answers
  without one, so the counter challenge is answered through the ordinary `DeviceSecret` and `setCounterKey` is not used.
- **A store of 0.1.0/0.1.1** is upgraded to format v2 at its first unlock; the cached unlock does not survive it, so
  the passcode is asked once after the update.
- **Replaced Welcomes**: a Welcome for a conversation this phone still has (`Joined.replaced.needsConfirmation`: a
  device removed and added back while away looks exactly like a member's fork) changes nothing until the person
  chooses: the thread shows "<inviter> added you to a conversation that replaces the one you have with <members>"
  with **Replace it** (`confirmReplace`) / **Keep mine** (`declineReplace`); the list marks it "Choose a copy";
  `pendingReplacements()` survives restarts (saved with the client). A Welcome after a removal this phone saw is
  "You were added back to this conversation."
- **Remove old devices** fetches each stale person's signed device list first (the core removes only after a list
  taken in within two minutes), on the button, never by itself; About shows the list versions this phone has.
- **The relay's new answers** (hearthd 0.144.0, `docs/chat.md` there): `chat-identity-set` replacing an existing key
  on an account **with a second factor** answers 403 `needs: code` (`reason` missing|wrong|reused|expired): chat is
  set up and unlocked, and a code box asks for the authenticator's six digits, a mailed code or a recovery code; the
  same body goes again with `code` (that request only; never kept). **Without a second factor** a new identity is
  allowed once an hour: "Setting chat up again (a new chat identity) is limited to once an hour on an account without
  a second factor. Try again in N minutes." Every 429 (claims, sends, the storage quota) says the relay's sentence and
  "Try again in N minutes" (`retry_after`); a 413 says the message is over 256 KiB.

## Privacy on the screen

- The whole chat screen (and its sheets) is covered while the app is not active -- the app switcher's picture, a
  call's banner -- and while the screen is recorded or mirrored (`UIScreen.isCaptured`). A screenshot cannot be
  stopped on iOS.
- The composer turns autocorrection off and sets no content type; the system keyboard may still learn words typed
  (a secure field would hide the text from the person too): a known limit.
- No message text in a log, a notification, the pasteboard (only Copy puts it there: this phone only, gone after two
  minutes), a URL or a window title. The app logs nothing of chat.

## Delivery

- **The WebSocket** `wss://chat.<bd>/api/live?since=<cursor>` with the bearer token and `X-Hearth-Device`; its
  `items` frames go through the same sync code as `chat-changes` pages. **The rule for dropped connections** is the web
  client's and hearth-cli's (`LivePolicy`): a frame at least every 25 s from the relay; none for 60 s and the socket is
  closed and reopened at once; a change of network (`NWPathMonitor`) or the way back to the foreground catches up with
  one `chat-changes` and reopens at once (a socket that spoke in the last 30 s is kept); otherwise 1, 2, 4 ... 60 s with
  jitter; two sockets that never open switch to the long poll (`chat-wait`, through the API) for five minutes.
- **Every page**: taken in by the core, the lists it asks for fetched (`chat-identity`), the records and the cursor
  written to the store, and only then acked (`chat-ack`: the relay deletes what every device acked).
- **In the background** (the app refresh task, about every 15 minutes, iOS's choice): chat is locked then, so nothing
  is decrypted -- `chat-changes` from the hint's cursor counts what waits, **without an ack and without moving the
  cursor**, and one content-free notification is raised per new batch: "New message", no sender, no text, its preview
  hidden on the lock screen too (`interruptionLevel .active`). Only when the person turned "Notify me of new messages"
  on in Chat settings -- the permission is asked then, never at launch. No push yet (plan DECIDE 1).

## Screens

The conversation list (Chats | Requests, unread counts, the last time, a request badge, search of this phone's
messages), a thread (bubbles, day separators, reply with a quote, reactions, Copy, a failed send with Send again), a
request's Accept / Decline / Block, a new chat or a group by exact address (suggestions from the Hearth address book,
`mail-recipients`; an address that cannot be reached is said plainly), a conversation's people (rename, add, take out,
leave), the **safety number** (60 digits in twelve groups and a QR code drawn with CoreImage, the verified mark; a
changed identity shown and accepted), and Chat settings (who may start a chat with me, message requests, the lock,
the passcode, notifications, this account's chat devices, forget chat on this phone).

## Tests

- 0.15.0: UI test81 (the alpha page, first use in one sentence and one button, a relaunch opens chat with nothing typed), test83 (settings with no lock items, Start again, Forget), test84 (nothing typed after a relaunch), test93 (the key gone: reset, everything erased, the one button), test100 (the setup screen's contents), test101-103 (the three resets, the probe line `store key hint epoch`); the unit tests of the old passcode screens (`ChatPasscodeTests`, `StrictSetupTests`) are kept for the Vault. Entry Code tests: `docs/entry-code.md`.
- 0.14.0: `StrictSetupTests` and `ResetRuleTests` (HearthKit; the three steps, a wrong word, another order, the epoch rule,
  the 409 code, the device-add body, the watching transport, pending removals after a reset). UI: test100 (the screens,
  hide/show, print sheet, save note, mismatch, Chat is ready), test101 (an alpha store), test102 (a higher relay epoch),
  test103 (the relay lost the identity); test81 is the ten animals behind More options, test83 no Change passcode.
- `swift test` in HearthKit: `LivePolicyTests` and `LiveConnectionTests` (the rule above with a fake clock and fake
  sockets: the watchdog at 60 s and no backoff after it, 4403 stops, the long-poll fallback, a wake reopening a stale
  socket), `ChatSyncTests` (the order ingest, lists, commit, ack; items seen twice; a locked store acks nothing; the
  locked background check never acks or moves the cursor and notifies once per batch), `ChatPasscodeTests`.
- `ChatRelayWordsTests` (0.13.1): the 403 `needs: code` answer, the reasons' words, `retry_after` waits, 413. UI:
  test95 (the code box: a wrong code said so, the right one publishes), test96 (a replaced Welcome: Replace it),
  test97 (an older store copy put back: refused as changed outside the app). Live: test98 (a real second factor: the
  realm asks, the authenticator's code confirms), test99 (added back after the peer removed and re-added the phone).
- `ChatReviewTests`: the identity check's three answers (only 404 is "none"), pending removals kept until the realm
  answers (offline and 5xx keep; 2xx and 404 drop), the suggested label. UI: test91 (the realm cannot answer: setup
  waits, Check again), test92 (Forget while the realm is down: said plainly, the removal pending, sent at the next
  start), test93 (the Keychain key gone: "cannot be opened", no wrong passcode counted, set up again).
- `ChatStaleTests` (0.1.1): the cleanup hands `chat-devices` over unchanged (the relay's real shape: `devices`,
  `revoked_at`, `key_packages`, `current`), removes what the core names and never this device, a failure throws (tried
  again); the words; skipped devices to addresses.
- UI tests with `-HearthDemoChat` (no realm; Bob has an old device on the made-up relay and Cat can be asked to set chat
  up again): test90 (Cat sets chat up again in a group: the new safety number accepted, Remove old devices); test81 (the animal grid, Lock now, a wrong order refused, a relaunch
  asks again), test82 (Bob's request, messages both ways, a reply and a reaction, a group of three named, the safety
  number and QR, verified, an unknown address refused), test83 (settings, the three-step passcode change, forget).
- test85-89: the live run on a real realm, step by step with hearth-cli on another machine (0.1.1: the app set up,
  reinstalled with its old device still on the relay, set up again: the old device removed by the app at once, the CLI
  user's chat with it worked with no hand-work).
