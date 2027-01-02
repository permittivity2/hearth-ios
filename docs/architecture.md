# Architecture

```
Hearth (app target, SwiftUI)
  HearthApp ── RootView ── OnboardingView | MainView (tabs) + EntryGateView (the Entry Code)
  AppModel (@Observable, @MainActor): phase, SuiteAPI, AbilityIndex, Account, Cache, SessionManager, EntryGate
  Mail/  MailRoot (stack on iPhone, 3-column split on iPad) · MailList · MessageView · ComposeView · OutboxView
  Drive/ DriveRoot · DriveFolder (by id) · Quick Look
  Notes/ NotesRoot (split) · NoteDetail (Markdown) · NoteEditor
  Chat/  ChatView ("Coming end of Q1 2027 or before") + ChatRepository
  Common/InviteBoxView.swift  the invite box: InviteField (under INBOX), InviteTitleControl (beside other titles)
  Common/ AppConfig (the xcconfig's values) · Theme · formatters
        │
HearthKit (Swift package)
  HearthAPI    Suite (base domain -> addresses) · HearthClient (URLSession, bearer, one retry after refresh, errors as
               the API's sentences, downloads, multipart from disk) · SuiteAPI (one function per ability) ·
               ChunkedUploader · Models · AbilityIndex
  HearthAuth   OAuthEndpoints (discovery, RFC 7591 registration, token, revoke) · PKCE · AuthorizationRequest ·
               WebSignIn (ASWebAuthenticationSession) · SecretStore (Keychain / memory) · SessionStore ·
               SessionManager (actor: token provider, single-flight refresh) · ConnectLink
  HearthCache  Cache (SwiftData: CachedList, OutboxMessage) · OutboxSender · MailPoll
```

**Flow of a call.** A view asks `model.api` (a `SuiteAPI`), which asks `HearthClient`; the client asks the
`SessionManager` actor for a token (refreshed first when it is within a minute of expiry), sends, and on a 401 asks
for a refresh once. Two callers that hit a 401 together share one refresh. A refresh the login refuses
(`invalid_grant`) forgets the session and puts the app back on the onboarding screen with a sentence.

**Lists.** Each list view shows the copy (`Cache.get`) at once with its age, asks the suite, and stores the answer
(`Cache.put`). A failure keeps the copy on screen and shows the API's sentence under the age line.

**Sending.** Compose puts the message in the outbox (`Cache.enqueue`, attachments copied into
`Application Support/Outbox/<id>/`) and asks for a round (`AppModel.flushOutbox`, one round at a time). A message the
suite refuses (4xx) stays with the sentence and is not sent again; a dropped connection ends the round. Rounds run at
start, when the network comes back (`NWPathMonitor`), on every return to the foreground and in the background check.

**Tests.** `HearthKit/Tests` (Swift Testing) covers the core without a network; `UITests` (XCUITest) runs the app.
