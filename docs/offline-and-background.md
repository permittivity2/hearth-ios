# Offline, the outbox, the background check, the lock, Quick Look

## The copy on the device (SwiftData)
| what | kept | replaced when |
|---|---|---|
| the folders (`mailboxes`) | all, with counts | each visit of Mail |
| a folder's headers (`mail-list`, `mail-drafts`) | the newest page (50) | the folder is asked again |
| a message (`mail-read`) | once opened | each opening |
| the notes (`notes-list`) and a note (`notes-get`) | the list; a note once opened | each unfiltered list; each opening |
| a drive folder (`drive-list`) | each folder visited | each visit |
| the ability index and the account | from sign-in | each start |

Every list shows "Updated <time> ago", or "Offline -- updated <time> ago" with the API's sentence when the suite did
not answer. Settings counts and clears the copy; sign-out removes it with the outbox.

## The outbox
Send queues the message and tries at once. Offline it waits ("N waiting in the outbox" on the mail list; the
outbox sheet lists each with its last error, Send now and Discard) and goes when the network returns, at the next
foreground, or in a background check. A refusal (4xx) is shown in the editor and not retried.

## New mail: what iOS allows
**iOS has no 15-minute polling.** Android's WorkManager runs a check every 15 minutes; iOS has nothing like it:

- `BGAppRefreshTask` (`<bundle id>.mailcheck`, scheduled no sooner than 15 minutes ahead each time the app goes to
  the background) runs **when iOS decides** -- from several times an hour to never, depending on how often the person
  opens the app, the battery and Low Power Mode. It asks `mail-changes` from the kept cursor, raises one local
  notification per new unseen message in INBOX (at most five), and sends the outbox.
- **Opening the app always checks** (`mail-changes`), so the lists are current on every return.
- **Real push** needs APNs, and APNs only delivers pushes signed with the publisher's key: a self-hosted suite would
  send through a small relay the publisher runs. That is a later item; v1 has no push.

Notifications are off until the person turns on "Notify me of new mail" in Settings (iOS asks once). The first
check only records the cursor, so an install does not notify of old mail.

## Recipient suggestions (0.11.0)
The compose's To, Cc and Bcc suggest addresses from what is on the device at once -- the contacts imported "On this
phone only" (`LocalContactsStore`), the copy of the suite's address book, the copy of Sent -- and from the phone's own
contacts when Settings' "Suggest from my phone's contacts" is on (read with `CNContactStore` on the phone, held in
memory for the session, never written to the copy, never sent, never logged). Online, the suite is asked too: only
the typed text, 150 ms after the last key (`mail-recipients`, else `contacts-list?q=`), a stale question cancelled
with its request, each answer kept in memory for the session (`RecipientAnswerCache`). Offline, the device's sources
only. `RecipientSuggester` merges by address and ranks: the address or the name starting with the text, starred,
uses x recency (half after 30 days), the phone-only ones last, then by name -- deterministic. The account's own
address, its masked addresses (`*@<local>.<domain>`) and aliases are never offered.

## The lock
`LocalAuthentication` with `deviceOwnerAuthentication`: Face ID or Touch ID, the passcode as the fallback. On by
default after sign-in on a device with a passcode; asked at a cold start and after five minutes in the background;
Settings turns it off. A device with no passcode cannot lock the app and Settings says so.

## Quick Look
A drive file or a mail attachment is downloaded into `Documents/Downloads/` (visible in the Files app: the app
sets `UIFileSharingEnabled` and `LSSupportsOpeningDocumentsInPlace`) and opened with Quick Look, which shows images,
PDFs, text and Office files, and offers share and save.
