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

## Recipient suggestions (0.11.0; server-only since 0.12.0)
The compose's To, Cc and Bcc suggest addresses from the suite only: at once from the app's copies of what the suite
answered (the Hearth address book, Sent), then the suite's answer -- `mail-recipients`, else `contacts-list?q=` --
with only the typed text sent, 150 ms after the last key, a stale question cancelled with its request, each answer
kept in memory a minute at most (`RecipientAnswerCache`, dropped after an import). Offline, the copies only.
`RecipientSuggester` merges by address and ranks: the address or the name starting with the text, starred
(`favorite`), uses x recency (half after 30 days), the address book before the recent ones, then by name --
deterministic. The account's own address, its masked addresses (`*@<local>.<domain>`) and aliases are never offered.
The phone's own contacts reach the suggestions only by being imported into the Hearth address book (Contacts,
"Import my phone's contacts into Hearth": a preview first, then `contacts-import` in batches, idempotent by a UID
made from the phone's identifier, a ledger of hashes on the device so the next import sends only what changed).

## The lock
Since 0.15.0 the app's only lock is the optional **Entry Code** (`docs/entry-code.md`): asked at a cold start, after the
entry timeout (15 minutes by default) and after the hidden lock; Face ID, Touch ID and the phone's passcode no longer open the
app. While it asks, a background check's new-mail notification says only "New mail" or a count.

## Quick Look
A drive file or a mail attachment is downloaded into `Documents/Downloads/` (visible in the Files app: the app
sets `UIFileSharingEnabled` and `LSSupportsOpeningDocumentsInPlace`) and opened with Quick Look, which shows images,
PDFs, text and Office files, and offers share and save.
