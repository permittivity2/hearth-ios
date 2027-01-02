# The Entry Code (0.15.0)

A short code, or a few pictures, that opens the app. Nothing else does: not Face ID, not Touch ID, not the phone's own
screen lock (the phone's lock is the phone's business). It is **optional**, it is for **this phone only**, and it is a
**gate, not encryption**: chat keeps its own protection (the device key, `docs/chat.md`), which this does not touch. It is
the twin of hearth-android 0.19.0 (`docs/entry-code.md` there): the same numbers, words and rules.

The old Face ID / Touch ID / passcode lock of 0.10.1-0.14.0 is gone (`AppLock`, `LockView`, the Settings switch and the
Face ID usage string). A person who had it on is asked once, after the update, with a sentence saying so.

## Setting one
After signing in the app asks once: **Set an Entry Code** or **Not now** (`EntryOfferView`). Settings > Entry Code does
the same later, and turns it off (it asks for the code first) and changes it (it asks for the current code first).
**Signing out of the last account, by any route (the person's or the suite's), clears the code and the answer to the
offer**; the next sign-in offers a new one.

The kind is chosen when the code is set, as an even 2 x 2 of equal buttons: **Characters**, **Animals**, **Cars and things
that go**, **Foods**. The code is entered twice.

- **Characters**: 4 to 32 (counted as people count them, after Unicode normalisation).
- **Animals**, **Cars and things that go**, **Foods**: 4 to 10 pictures, picked in order, from a fixed grid of 24 (the
  order never changes, so it is quick to enter). A picture may be picked again. Every tile is at least 64 points and has
  a spoken name for VoiceOver ("Water buffalo", "Fire truck", "Ice cream"). Nothing marks a picked tile (a neighbour could
  read it): the picks show as filled dots and a count; **Show my picks** names them while the person wants to see them.
  A pick is stored by its **name** (`water-buffalo`, `fire-truck`, `pizza`), never a glyph, because the phone's emoji art
  differs from one iOS to the next. The animals are the drawings of the chat grid (`AnimalIcon`); cars and foods are emoji.

Kept as a salted PBKDF2-HMAC-SHA256 hash (60,000 rounds, CommonCrypto) in one Keychain item of its own
(`<bundle id>.entry`, this device only, after the first unlock): the hash, the kind, the count of wrong tries, when a wait
began, the person's own timeout, and whether the offer was answered. Never the code.

## When it is asked
- on a **cold start** (a new process) and after the phone restarts;
- after the app was **away for the entry timeout**. The realm's default is 15 minutes; the person chooses any length up to
  the realm's maximum (28 days) in Settings, typed as minutes (`90`) or with units `w d h m` combined (`2d4h5m`, any case),
  or with the buttons 1 minute, 15 minutes, 1 hour, 1 day, 1 week. Above the maximum the app says so in a sentence. The
  time away is the monotonic clock's (`CLOCK_MONOTONIC`, which keeps counting while the phone sleeps), so a wall clock set
  back does not keep the app open;
- after the **hidden lock**.

Never while the app is in front and in use.

## The hidden lock
Press and hold (0.8 seconds) the top of any screen, in the middle of the navigation bar, where the title is. The app closes
behind the code at once, chat's keys leave memory and its live connection closes. It is never labelled; Settings > Entry Code
says where it is, in one sentence. It is one recognizer on each window (`HiddenLockRecognizer`), so it works on large titles
and inline ones alike; it never cancels a touch and never begins on a control, so the bar's buttons keep working (iOS 26 makes the title itself a control,
`_UINavigationBarTitleControl`: that one is the place to press and is let through). The zone is
the middle 40 % of the width and the bar's height under the status bar. (On Mail a press there can also open the account
switcher's menu, which the code screen covers: the menu is still open under it when the app is let in.)

## Wrong codes
Two wrong tries are free; the third waits **10 minutes**; each further wrong try waits longer: 1 hour, 12 hours, 1 day,
1 week, 1 month (30 days), 1 year, 10 years, 100 years. The screen counts down ("Try again in 9 min 40 s") and the right
code is refused meanwhile. A right code starts the count again. The count and the time the wait began (wall clock,
monotonic clock and the boot id) are kept in the Keychain and survive the app being closed. The wait is measured with the
larger of the two clocks, so setting the wall clock back does not shorten it (after a restart of the phone only the wall
clock is left, which is the limit of a phone with no trusted time). It keeps a curious friend out; it is not the
protection of the data: anyone who knows the account's password can choose a new code at once.

## Forgot it?
On the code screen, **Forgot it?** signs in again through the app's ordinary sign-in (the suite's page: password and second
factor; the request carries `prompt=login`, asking the suite to ask for the password even when the sheet still has a
session -- a suite that ignores it behaves as an ordinary sign-in) and then lets the person choose a **new** code, of any
kind. Nothing is lost: it is the same account, its copy and its chat are untouched. Until then the app shows only the code
screen.

## While locked
- The **app switcher's picture is blank**: while a code is set and the app is not in front (`scenePhase` is not active),
  `EntryShield` covers everything (and chat's own `ChatShield` still covers a recorded or mirrored screen).
- **Notifications show no text**: while the app asks for the code (or would by now) a new-mail notification says
  "New mail" or "3 new messages", with no sender, subject or address, one per account (`EntryNotice`); it is removed when the
  code is right. Chat's notification already says only "New message". Unlocked, notifications behave as before.
- The code screen is a **window of its own** above every other window of the app (`EntryGateWindow`, `windowLevel` alert + 100,
  `accessibilityViewIsModal`), so nothing presented from the app -- a sheet, a menu such as the account switcher's, an alert --
  shows over it or can be touched behind it (found in a test: the switcher's menu had stayed open over an in-tree overlay). The app
  under it is also `allowsHitTesting(false)` and hidden from VoiceOver.

## The realm's name and numbers
`realm_name` of the account answer is what the code screen shows (else the app's name); the optional service will be
"<realm name> Vault" (never "Hearth Vault"), and nothing of it is built yet. `app.entry_code.default_timeout_minutes` and
`max_timeout_minutes` are the default and the maximum timeout; a suite that sends none gets 15 and 40320. `vault` is read
(`available`, `available_until`, `enrolled`) and shown nowhere.

## In the code
`HearthKit/Sources/HearthEntry/`: `EntryRules.swift` (the kinds, the three grids, the rules, the hash, the wait schedule,
the timeout parser, the locked-notification words: pure) and `EntryVault.swift` (the record, with an injectable clock and
storage). `App/Sources/Entry/`: `EntryGate.swift` (when it asks), `EntryPlatform.swift` (the clocks, the boot id, the
Keychain item), `EntryWidgets.swift` (the grid, the dots, the hidden-lock title), `EntryScreens.swift` (setup, offer, the
code screen, Settings, the shield). Tests: `HearthKit/Tests/HearthKitTests/EntryCodeTests.swift` (unit) and
`UITests/V0150UITests.swift` (test110-114) and test75 (the offer once, off by default).

## With chat
Chat no longer has a lock of its own: its store opens with the phone's device key and nothing is typed. While the code is
asked, chat opens nothing (no key in memory); the hidden lock, the time away and going to the background close the chat
store in memory, and the right code opens it again.
