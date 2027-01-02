import SwiftUI
import Network
import UserNotifications
import BackgroundTasks
import HearthAPI
import HearthAuth
import HearthCache
import HearthChatKit
import HearthEntry

/// The app's state: signed out (the onboarding), or one or more attached accounts -- each a suite with its session,
/// API, index, copy on the device and outbox (`AccountContext`) -- one of them active: the one Mail, Drive, Notes and
/// Search show. One instance, made by `HearthApp`, handed to every screen through the environment; the screens read
/// the active account through the forwarding properties below (`api`, `index`, `cache`, `mail`, ...).
@MainActor
@Observable
final class AppModel {
    enum Phase: Equatable { case starting, signedOut, signedIn }

    private(set) var phase: Phase = .starting
    /// Every attached account, in the order attached.
    private(set) var accounts: [AccountContext] = []
    /// The account on screen (remembered across launches).
    private(set) var activeId: String?
    var signInError: String?
    var signingIn = false
    /// The suite and address a connect link (or a scanned QR) gave the onboarding or the Modify screen.
    var connect: ConnectLink?
    /// The Modify Hearth Domains screen (the account menu's last item; a connect link for a suite not attached).
    var showModifyDomains = false
    var online = true
    /// Bumped when a list should be asked again (an outbox round sent something, the app came back).
    var refreshTick = 0
    /// Bumped when the person changes the order of the tabs (Settings, Tab order).
    var tabOrderTick = 0
    /// A message a notification's tap asked for: the mail list of its account opens it.
    var openRequest: MailNotificationRoute?
    /// The tab on screen (0.8.0: in the model, so an action switches tabs -- "Open in Drive", "Add to Notes and edit").
    var selectedTab = "mail"
    /// Bumped for a tab each time it is chosen: its screens are built afresh, so a tab always opens at its root.
    var tabGeneration: [String: Int] = [:]
    /// The folder Drive opens at the next time it is chosen (the chain from the top).
    var driveRoute: DriveRoute?
    /// The note Notes opens at the next time it is chosen (and whether in the editor).
    var notesRoute: NotesRoute?
    /// A short line over the tab bar for a moment ("Added to Notes").
    var toast: String?
    /// The calendar AI's suggestions, per account, for the mail list's long press (`calendar-suggestions`).
    var mailSuggestions: [String: [CalSuggestion]] = [:]
    /// One message's suggestions asked of a suite that answers them by message (hearthd 0.124.0), by
    /// "<account>|<mailbox>|<uid>": the long press says "Edit calendar entry" for those it knows have one.
    var messageSuggestions: [String: [CalSuggestion]] = [:]
    /// The bar over the tab bar after a move ("Archived  Undo") or a refused one (the suite's sentence) (`MailBar`).
    var mailBar: MailBar?
    /// The row the mail list scrolls to (a message an Undo put back).
    var mailReveal: MailSelection?
    /// What a swipe on a message does (Settings > Mail > Swipe actions), for every account on this device.
    var swipeRight: SwipeAction = SwipeAction(stored: UserDefaults.standard.string(forKey: SwipeAction.rightKey), fallback: SwipeAction.defaultRight) {
        didSet { UserDefaults.standard.set(swipeRight.rawValue, forKey: SwipeAction.rightKey) }
    }
    var swipeLeft: SwipeAction = SwipeAction(stored: UserDefaults.standard.string(forKey: SwipeAction.leftKey), fallback: SwipeAction.defaultLeft) {
        didSet { UserDefaults.standard.set(swipeLeft.rawValue, forKey: SwipeAction.leftKey) }
    }
    /// 0.10.0: when a mail's remote content loads by itself (Settings > Mail: reading > Remote content), and whether a
    /// message opens as its HTML or its plain text (Show messages as), for every account on this device.
    var remotePolicy: RemotePolicy = RemotePolicy(stored: UserDefaults.standard.string(forKey: RemotePolicy.key)) {
        didSet { UserDefaults.standard.set(remotePolicy.rawValue, forKey: RemotePolicy.key) }
    }
    var showAs: ShowAs = ShowAs(stored: UserDefaults.standard.string(forKey: ShowAs.key)) {
        didSet { UserDefaults.standard.set(showAs.rawValue, forKey: ShowAs.key) }
    }
    /// Whether a sender is in the account's contacts, by "<account>|<address>": asked once per address (contacts-list).
    var contactSenders: [String: Bool] = [:]
    /// Light, dark or as the system is (Settings).
    var appearance: Appearance = Appearance(stored: UserDefaults.standard.string(forKey: Appearance.key)) {
        didSet { UserDefaults.standard.set(appearance.rawValue, forKey: Appearance.key) }
    }
    /// The sign-in sheet: private (no Safari cookies, no system alert) or shared with Safari (`WebSignIn`).
    var signInMode: SignInMode = SignInMode(stored: UserDefaults.standard.string(forKey: SignInMode.key)) {
        didSet { UserDefaults.standard.set(signInMode.rawValue, forKey: SignInMode.key) }
    }

    /// The Chat tab's stack (0.13.0): kept here, so an action can open a conversation; emptied when the tab is chosen.
    var chatPath: [ChatRoute] = []
    /// Chat per attached account (`ChatModel`), made when first needed.
    private var chatModels: [String: ChatModel] = [:]
    /// The unread count of the active account's chat (the Chat tab's badge).
    var chatUnread = 0

    /// The whole store; each account sees its part (`Cache.scoped`).
    let rootCache: Cache
    let endpoints = OAuthEndpoints()
    /// The phone's Entry Code (optional): the gate in front of the whole app (`EntryGate`).
    let entry = EntryGate()
    private let sessionStore: SessionStore
    private let monitor = NWPathMonitor()
    private var webSignIn: WebSignIn?
    private let urlSession: URLSession
    private let noAccountCache: Cache
    static let activeKey = "activeAccount"

    init() {
        let keychain = KeychainStore(service: AppConfig.bundleId + ".session")
        sessionStore = SessionStore(store: keychain)
        // the copy on the device; an in-memory one when the store cannot open (it is only a copy)
        rootCache = (try? Cache()) ?? (try! Cache(inMemory: true))
        noAccountCache = rootCache.scoped("-")
        let args = TestHooks.arguments
        // `-HearthDemoInvites` (the UI tests, with the demo accounts): the invite box's three calls answered by a mock,
        // everything else offline
        urlSession = args.contains("-HearthDemoSuite") ? DemoSuiteProtocol.session
            : args.contains("-HearthDemoInvites") ? DemoInvitesProtocol.session
            : args.contains("-HearthSimulateOffline") ? OfflineURLProtocol.session : .shared
        // `-HearthResetState` (the UI tests): a fresh install's state -- before the accounts are read
        if args.contains("-HearthResetState") {
            sessionStore.removeAllAccounts()
            rootCache.clearAll()
            for k in ["lockEnabled", EntryGate.oldLockKey, "notifyNewMail", Appearance.key, SignInMode.key, Self.activeKey, SwipeAction.rightKey, SwipeAction.leftKey, RemotePolicy.key, ShowAs.key, "suggestPhoneContacts"] { UserDefaults.standard.removeObject(forKey: k) }
            remotePolicy = .default; showAs = .html
            swipeRight = SwipeAction.defaultRight; swipeLeft = SwipeAction.defaultLeft
            for k in UserDefaults.standard.dictionaryRepresentation().keys where k.hasPrefix("tabOrder:") || k.hasPrefix("mailFilter:") || k.hasPrefix("attachmentFolder:") || k.hasPrefix("remoteImages:") || k.hasPrefix("leftOnPhoneAsked:") { UserDefaults.standard.removeObject(forKey: k) }
            try? FileManager.default.removeItem(at: LocalContactsStore.defaultFolder)
            try? FileManager.default.removeItem(at: ImportLedger.defaultFolder)
            // chat of a fresh install: no store, no Keychain secret, no hint (the Simulator has no enclave key)
            try? FileManager.default.removeItem(at: ChatFiles.folder)
            for svc in [ChatDeviceKey.service, ChatEpochStore.service, ChatHintStore.service, PendingRemovalStore.service] + LegacyChatItems.services {
                SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: svc] as CFDictionary)
            }
            // the Entry Code of a fresh install: none
            KeychainEntryStorage.eraseAll()
            entry.reset()
            UserDefaults.standard.removeObject(forKey: ChatModel.notifyKey)
        }
        // `-HearthDemoAccounts` (the UI tests, with -HearthSimulateOffline): two attached accounts with copies of their
        // inboxes, nothing asked of a suite
        if args.contains("-HearthDemoAccounts") { DemoAccounts.seed(store: sessionStore, cache: rootCache) }
        // `-HearthDemoChatDropSecret`: the first demo account's chat key gone from the Keychain while its store stays
        // (a restore from a backup): chat must say it has been reset, never open
        if args.contains("-HearthDemoChatDropSecret") { ChatDeviceKey.erase(account: DemoAccounts.first.id) }
        // `-HearthDemoChatForgetEpoch`: the first demo account's chat store as the alpha made it: no epoch recorded beside it
        if args.contains("-HearthDemoChatForgetEpoch") { ChatEpochStore.remove(account: DemoAccounts.first.id) }
        // `-HearthDemoAddressBook` (with the demo accounts): the first one's calendar and contacts, from its copy
        if args.contains("-HearthDemoAddressBook") { DemoAddressBook.seed(cache: rootCache) }
        // `-HearthDemoSentCopy` (with the demo accounts, offline too): the first account's copy of Sent;
        // `-HearthDemoLeftOnPhone`: two cards of the retired "On this phone only" list (the one-time offer to upload them)
        if args.contains("-HearthDemoSentCopy") { DemoSuiteProtocol.seed0110(cache: rootCache.scoped(DemoAccounts.first.id), account: DemoAccounts.first.id) }
        if args.contains("-HearthDemoLeftOnPhone") { DemoSuiteProtocol.seedLeftOnPhone(account: DemoAccounts.first.id) }
        // `-HearthDemoSuite` (with both): the 0.7.0 abilities listed too, answered by `DemoSuiteProtocol`
        if args.contains("-HearthDemoSuite") {
            let c = rootCache.scoped(DemoAccounts.first.id)
            var i = c.get(Cache.indexKey, as: AbilityIndex.self)?.value ?? AbilityIndex()
            let replaced = Set(["calendar-add"] + DemoSuiteProtocol.abilities080.map(\.id))
            i.abilities = i.abilities.filter { !replaced.contains($0.id) } + DemoSuiteProtocol.abilities + DemoSuiteProtocol.abilities080
            // `-HearthDemo0100`: 0.10.0's entire email (hearthd 0.126.0) and the Amazon mail with its remote content
            if args.contains("-HearthDemo0100") {
                DemoSuiteProtocol.v0100 = true
                let newer = Set(DemoSuiteProtocol.abilities0100.map(\.id))
                i.abilities = i.abilities.filter { !newer.contains($0.id) } + DemoSuiteProtocol.abilities0100
            }
            // `-HearthDemo090`: 0.9.0's suite fields (hearthd 0.124.0) and mail moves answered with their new UID
            if args.contains("-HearthDemo090") {
                DemoSuiteProtocol.v090 = true
                let newer = Set(DemoSuiteProtocol.abilities090.map(\.id))
                i.abilities = i.abilities.filter { !newer.contains($0.id) } + DemoSuiteProtocol.abilities090
            }
            // `-HearthDemo0110`: the compose's suggestions (mail-recipients) and the phone import (contacts-import)
            // answered by the made-up suite
            if args.contains("-HearthDemo0110") {
                DemoSuiteProtocol.v0110 = true
                let newer = Set(DemoSuiteProtocol.abilities0110.map(\.id))
                i.abilities = i.abilities.filter { !newer.contains($0.id) } + DemoSuiteProtocol.abilities0110
            }
            // `-HearthDemoChat`: the chat relay's abilities, answered by `DemoChat`
            if args.contains("-HearthDemoChat") {
                i.abilities = i.abilities.filter { !$0.id.hasPrefix("chat-") } + DemoChat.abilities
            }
            c.put(Cache.indexKey, i)
            var card = c.get(ContactsQueue.cardKey("ann"), as: Contact.self)?.value
            card?.hasPhoto = true
            if let card { c.put(ContactsQueue.cardKey("ann"), card) }
        }
        // `-HearthAppearance light|dark|system` and `-HearthSignInMode private|safari` (the UI tests)
        if let i = args.firstIndex(of: "-HearthAppearance"), i + 1 < args.count, let a = Appearance(rawValue: args[i + 1]) {
            UserDefaults.standard.set(a.rawValue, forKey: Appearance.key)
        }
        if let i = args.firstIndex(of: "-HearthSignInMode"), i + 1 < args.count, let m = SignInMode(rawValue: args[i + 1]) {
            UserDefaults.standard.set(m.rawValue, forKey: SignInMode.key)
        }
        if let i = args.firstIndex(of: "-HearthRemotePolicy"), i + 1 < args.count, let p = RemotePolicy(rawValue: args[i + 1]) {
            UserDefaults.standard.set(p.rawValue, forKey: RemotePolicy.key)
        }
        remotePolicy = RemotePolicy(stored: UserDefaults.standard.string(forKey: RemotePolicy.key))
        showAs = ShowAs(stored: UserDefaults.standard.string(forKey: ShowAs.key))
        appearance = Appearance(stored: UserDefaults.standard.string(forKey: Appearance.key))
        signInMode = SignInMode(stored: UserDefaults.standard.string(forKey: SignInMode.key))
        monitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                guard let self else { return }
                let was = self.online
                self.online = path.status == .satisfied
                // chat's live connection: any change of the path (Wi-Fi <-> cellular, back online) reconnects at once
                for c in self.chatModels.values { c.networkChanged() }
                if self.online && !was { await self.flushOutbox() }
            }
        }
        monitor.start(queue: DispatchQueue(label: "hearth.network"))
        wireEntry()
    }

    // MARK: the active account, as the screens read it

    var active: AccountContext? { accounts.first { $0.id == activeId } ?? accounts.first }
    var api: SuiteAPI? { active?.api }
    var index: AbilityIndex { active?.index ?? .empty }
    var account: Account? { active?.account }
    var baseDomain: String? { active?.baseDomain }
    var cache: Cache { active?.cache ?? noAccountCache }
    var mail: MailState {
        get { active?.mail ?? MailState() }
        set { active?.mail = newValue }
    }
    var mailNotice: String? {
        get { active?.mailNotice }
        set { active?.mailNotice = newValue }
    }
    var outboxCount: Int { active?.outboxCount ?? 0 }
    var lastOutboxError: String? { active?.lastOutboxError }

    func context(_ id: String) -> AccountContext? { accounts.first { $0.id == id } }

    /// The unread counts: the total (the app icon) and the accounts not on screen (the red number by the menu).
    var unreadTotals: UnreadTotals {
        UnreadTotals(unread: Dictionary(accounts.map { ($0.id, $0.unread) }, uniquingKeysWith: +), active: active?.id)
    }

    // MARK: start

    func start() async {
        // 0.2.0 kept one session: it becomes the first account, its copy and outbox with it -- no new sign-in
        if let migrated = sessionStore.migrateLegacySession() {
            rootCache.adoptUnscoped(into: migrated)
            if UserDefaults.standard.string(forKey: Self.activeKey) == nil { UserDefaults.standard.set(migrated, forKey: Self.activeKey) }
        }
        for record in sessionStore.accounts() where sessionStore.session(record.id) != nil {
            accounts.append(makeContext(record))
        }
        // a record whose session is gone (the Keychain lost it) is dropped
        for record in sessionStore.accounts() where context(record.id) == nil {
            sessionStore.removeAccount(record.id, redirect: AppConfig.redirectURI)
        }
        guard !accounts.isEmpty else {
            phase = .signedOut
            entry.started(hasAccounts: false)
            return
        }
        let remembered = UserDefaults.standard.string(forKey: Self.activeKey)
        activeId = context(remembered ?? "")?.id ?? accounts.first?.id
        phase = .signedIn
        entry.started(hasAccounts: true)
        if TestHooks.arguments.contains("-HearthNotifyOnForeground") {
            notifyNewMail = true
            _ = await Notifier.requestPermission()
        }
        await updateBadge()
        for ctx in accounts {
            await refreshIndex(ctx)
            await flushOutbox(ctx)
        }
        await retryChatRemovals()
        // the poll's bookmark per account: the first check only sets the cursor
        await checkMail(notifyActive: false, notifyOthers: false)
        startForegroundPoll()
        await scheduleAlarms()
    }

    // MARK: reminders (the events' display alarms as local notifications)

    /// The display reminders of the next two weeks' events of every account, as local notifications (an email
    /// reminder is the suite's to send). Asked again at the start, on the way back to the foreground and after an
    /// event is saved; the earlier plan is replaced. Nothing is asked of the person here: the permission is asked when
    /// a reminder is added.
    func scheduleAlarms() async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }
        var fires: [(AlarmPlan.Fire, String)] = []
        let now = Date()
        let from = CalTime.day(now)
        let to = CalTime.day(now.addingTimeInterval(15 * 86400))
        for ctx in accounts where ctx.index.hasCalendar {
            guard let list = try? await ctx.api.calendarEvents(from: from, to: to) else { continue }
            fires += AlarmPlan.fires(list.items, now: now, account: ctx.id).map { ($0, ctx.id) }
        }
        let waiting = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix("alarm|") }
        center.removePendingNotificationRequests(withIdentifiers: waiting)
        for (f, account) in fires.sorted(by: { $0.0.at < $1.0.at }).prefix(48) {
            let c = UNMutableNotificationContent()
            c.title = f.title
            c.body = f.body
            if accounts.count > 1, let label = context(account)?.label { c.subtitle = label }
            c.sound = .default
            c.userInfo = ["kind": "alarm", "alarmAccount": account]
            let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: f.at)
            try? await center.add(UNNotificationRequest(identifier: f.id, content: c, trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)))
        }
    }

    private func makeContext(_ record: AccountRecord) -> AccountContext {
        let ctx = AccountContext(record: record, store: sessionStore, endpoints: endpoints, cache: rootCache, urlSession: urlSession)
        let id = record.id
        let onSignedOut: @Sendable () async -> Void = { [weak self] in await self?.signedOutByServer(id) }
        Task { await ctx.sessions.setOnSignedOut(onSignedOut) }
        ctx.refreshOutboxCount()
        return ctx
    }

    func refreshIndex() async { if let active { await refreshIndex(active) } }

    func refreshIndex(_ ctx: AccountContext) async {
        if let i = try? await ctx.api.index() { ctx.index = i; ctx.cache.put(Cache.indexKey, i) }
        await loadInvites(ctx, force: true)
        if let a = try? await ctx.api.account() {
            ctx.account = a
            ctx.cache.put(Cache.accountKey, a)
            if ctx.email != a.email {
                ctx.email = a.email
                try? sessionStore.upsert(AccountRecord(id: ctx.id, baseDomain: ctx.baseDomain, email: a.email))
            }
        }
    }

    // MARK: the reply-from identities (`mail-identities`, hearthd 0.117.0)

    /// The addresses the account may write from, asked again when older than five minutes (or `force`); the copy
    /// stays while offline, and a suite without the ability leaves the fallback (its address and its own domain).
    func loadIdentities(_ ctx: AccountContext, force: Bool = false) async {
        guard ctx.index.abilities.isEmpty || ctx.index.has("mail-identities") else { ctx.identities = nil; return }
        if !force, let t = ctx.identitiesAsked, Date().timeIntervalSince(t) < 300 { return }
        ctx.identitiesAsked = Date()
        do {
            let i = try await ctx.api.mailIdentities()
            ctx.identities = i
            ctx.cache.put(Cache.identitiesKey, i)
        } catch let e as APIError where e.status == 404 {
            ctx.identities = nil
            ctx.cache.remove(Cache.identitiesKey)
        } catch {
            // offline: the copy stays
        }
    }

    // MARK: the invite box (`invites`, `invite-send`; the suite's docs/invites.md)

    /// The active account's invite box, asked again when older than half a minute (or `force`).
    func loadInvites(force: Bool = false) async { if let active { await loadInvites(active, force: force) } }

    func loadInvites(_ ctx: AccountContext, force: Bool = false) async {
        // only where the suite lists the box (an index not known yet: ask; a 404 says there is none)
        guard ctx.index.abilities.isEmpty || ctx.index.hasInvites else {
            ctx.invites = nil; ctx.cache.remove(Cache.invitesKey); return
        }
        if !force, let t = ctx.invitesAsked, Date().timeIntervalSince(t) < 30 { return }
        ctx.invitesAsked = Date()
        do {
            let s = try await ctx.api.invites()
            ctx.invites = s
            ctx.cache.put(Cache.invitesKey, s)
        } catch let e as APIError where e.status == 404 || e.status == 403 {
            // no box on this suite (or a token that may not see it)
            ctx.invites = nil
            ctx.cache.remove(Cache.invitesKey)
        } catch {
            // offline: the copy stays
        }
    }

    /// Send an invite as the account on screen when the box was pressed. The count goes down at once from the
    /// answer and is asked again; a refusal comes back in the suite's words.
    func sendInvite(_ address: String) async -> InviteOutcome {
        guard let ctx = active else { return InviteOutcome(sent: false, words: String(localized: "No account is attached.")) }
        do {
            let r = try await ctx.api.inviteSend(address: address)
            if let s = ctx.invites { ctx.invites = InviteBox.after(s, sent: r) }
            await loadInvites(ctx, force: true)
            return InviteOutcome(sent: true, words: InviteBox.sentWords(r, to: address), link: r.link)
        } catch {
            if let e = error as? APIError, e.status == 403 { await loadInvites(ctx, force: true) }
            return InviteOutcome(sent: false, words: userMessage(error))
        }
    }

    // MARK: switching

    /// Mail, Drive, Notes and Search show `id` from now on (and at the next launch).
    func switchTo(_ id: String) {
        guard let ctx = context(id), ctx.id != active?.id else { return }
        activeId = ctx.id
        UserDefaults.standard.set(ctx.id, forKey: Self.activeKey)
        refreshTick += 1
        Task { await updateBadge() }
    }

    // MARK: sign-in (the first account, or attaching another)

    /// Discovery, registration (once per suite), the login in the web sheet, the code exchange, the index. The
    /// account is attached beside the others (the same suite and address again: its tokens are replaced) and becomes
    /// the active one.
    @discardableResult
    func signIn(domain: String, email: String?, forceLogin: Bool = false) async -> Bool {
        signInError = nil
        signingIn = true
        defer { signingIn = false }
        do {
            let suite = try Suite.of(domain)
            let found = try await endpoints.discover(suite)
            let redirect = AppConfig.redirectURI
            let clientId: String
            if let known = sessionStore.clientId(for: suite.baseDomain, redirect: redirect) {
                clientId = known
            } else {
                clientId = try await endpoints.register(found.oauth, request: ClientRegistrationRequest(
                    redirectUris: [redirect], clientName: AppConfig.appName, softwareVersion: AppConfig.version,
                    clientUri: AppConfig.sourceURL?.absoluteString))
                sessionStore.saveClientId(clientId, for: suite.baseDomain, redirect: redirect)
            }
            let hint = email.flatMap { ConnectLink.looksLikeEmail($0) ? $0 : nil }
            let request = AuthorizationRequest(oauth: found.oauth, suite: suite, clientId: clientId, redirectUri: redirect, loginHint: hint, forceLogin: forceLogin)
            let web = WebSignIn(ephemeral: signInMode == .private)
            webSignIn = web
            guard let callback = try await web.run(request) else {
                // closed without an answer: perhaps the login did not know this app any more (its client removed
                // at the suite); the next attempt registers it again
                sessionStore.forgetClientId(for: suite.baseDomain, redirect: redirect)
                return false
            }
            switch request.parse(callback: callback) {
            case .denied(let why):
                signInError = why
                return false
            case .code(let code):
                let tokens = try await endpoints.exchange(found.oauth, clientId: clientId, code: code, verifier: request.pkce.verifier, redirectUri: redirect)
                let tokenSet = TokenSet.from(tokens, now: Date().timeIntervalSince1970)
                // who signed in: the suite's answer, else the address typed
                let probe = SuiteAPI(client: HearthClient(suite: suite, tokens: StaticToken(tokenSet.accessToken), session: urlSession, userAgent: "Hearth-iOS/\(AppConfig.version)"))
                let who = (try? await probe.account())?.email ?? hint
                let existing = sessionStore.accounts().first { $0.isSame(baseDomain: suite.baseDomain, email: who) }
                let id = existing?.id ?? UUID().uuidString
                let session = StoredSession(baseDomain: suite.baseDomain, email: who, clientId: clientId, oauth: found.oauth, tokens: tokenSet)
                try sessionStore.save(session, for: id)
                try sessionStore.upsert(AccountRecord(id: id, baseDomain: suite.baseDomain, email: who))
                let ctx = makeContext(AccountRecord(id: id, baseDomain: suite.baseDomain, email: who))
                if let i = accounts.firstIndex(where: { $0.id == id }) { accounts[i] = ctx } else { accounts.append(ctx) }
                await refreshIndex(ctx)
                connect = nil
                activeId = id
                UserDefaults.standard.set(id, forKey: Self.activeKey)
                phase = .signedIn
                showModifyDomains = false
                refreshTick += 1
                // the new account's bookmark for the poll
                await checkMail(ctx, notify: false)
                await updateBadge()
                startForegroundPoll()
                return true
            }
        } catch {
            signInError = userMessage(error)
            return false
        }
    }

    /// Sign out of the active account (Settings).
    func signOut() async {
        if let active { await detach(active.id) }
    }

    /// Detach an account: its tokens revoked at its suite (best effort), its Keychain items, its copy, its outbox and
    /// its notifications removed from this device. Nothing on the suite changes. The next account becomes active;
    /// with none left, the onboarding.
    func detach(_ id: String, revoke: Bool = true) async {
        guard let ctx = context(id) else { return }
        // chat on this phone goes with the account: the device leaves the account's chat devices while the token works
        await chatModel(for: ctx)?.forget()
        chatModels[id] = nil
        if revoke { await ctx.sessions.revokeAndSignOut() } else { await ctx.sessions.forget() }
        removeLocal(ctx)
    }

    private func removeLocal(_ ctx: AccountContext) {
        sessionStore.removeAccount(ctx.id, redirect: AppConfig.redirectURI)
        ctx.cache.clearAll()
        TabOrder.reset(account: ctx.id)
        LocalContactsStore(account: ctx.id).removeAll()
        ImportLedger(account: ctx.id).removeAll()
        let gone = ctx.id
        Task { await Notifier.remove(account: gone) }
        accounts.removeAll { $0.id == ctx.id }
        if activeId == ctx.id || context(activeId ?? "") == nil {
            activeId = accounts.first?.id
            if let a = activeId { UserDefaults.standard.set(a, forKey: Self.activeKey) } else { UserDefaults.standard.removeObject(forKey: Self.activeKey) }
        }
        if accounts.isEmpty {
            phase = .signedOut
            showModifyDomains = false
            stopForegroundPoll()
            // the last account went, the person's own sign-out or the suite's: nothing is left to guard
            entry.reset()
        }
        refreshTick += 1
        Task { await updateBadge() }
    }

    private func signedOutByServer(_ id: String) async {
        guard let ctx = context(id) else { return }
        // the refresh was refused: the app was disconnected, or its client removed; register afresh next time
        sessionStore.forgetClientId(for: ctx.baseDomain, redirect: AppConfig.redirectURI)
        let label = ctx.label
        removeLocal(ctx)
        let why = String(localized: "The suite signed \(label) out of this app (it was disconnected on the account page, or the sign-in aged out). Sign in again to attach it.")
        if accounts.isEmpty { signInError = why } else { active?.mailNotice = why }
    }

    // MARK: links

    func handle(url: URL) {
        guard let link = ConnectLink.parse(url) else { return }
        connect = link
        guard phase == .signedIn else { return }
        // a suite and address already attached: show it; another: the Modify screen, filled in
        if let known = accounts.first(where: { $0.baseDomain == link.baseDomain && (link.email == nil || $0.label.lowercased() == AccountLabel.address(email: link.email, baseDomain: $0.baseDomain).lowercased() || $0.account?.email.lowercased() == link.email?.lowercased()) }) {
            switchTo(known.id)
            connect = nil
        } else {
            signInError = nil
            showModifyDomains = true
        }
    }

    /// A notification's tap: its account on screen, its message open.
    func open(_ route: MailNotificationRoute) {
        guard context(route.account) != nil else { return }
        switchTo(route.account)
        openRequest = route
        choose(tab: "mail")
    }

    // MARK: outbox

    func refreshOutboxCount() { active?.refreshOutboxCount() }

    /// Every account's outbox.
    static var addressRepairDone = Set<String>()

    func flushOutbox() async {
        for ctx in accounts { await flushOutbox(ctx) }
    }

    /// One round at a time per account: the start, the network's return and the foreground may all ask at once.
    func flushOutbox(_ ctx: AccountContext) async {
        guard !ctx.flushing else { return }
        ctx.flushing = true
        defer { ctx.flushing = false }
        // once a run: messages refused as "not an address" by an older version's lists go again, read properly
        if Self.addressRepairDone.insert(ctx.id).inserted, ctx.cache.repairRefusedAddresses() > 0 { ctx.refreshOutboxCount() }
        let index = ctx.index
        let api = ctx.api
        let sender = OutboxSender(cache: ctx.cache) { request, files, draftUid in
            if files.isEmpty {
                _ = try await api.mailSend(request)
            } else {
                guard index.mailSendTakesFiles || index.abilities.isEmpty else {
                    throw APIError(status: 400, message: String(localized: "this suite's mail-send takes no attachments"))
                }
                _ = try await api.mailSend(request, files: files.map { ($0.lastPathComponent, Files.mimeType(for: $0), $0) })
            }
            if let draftUid { try? await api.draftDelete(uid: draftUid) }
        }
        let sent = await sender.flush()
        // the address book's changes made offline go with the mail (Contacts/ContactsSync.swift)
        await ContactsSync.shared.flush(ctx)
        ctx.refreshOutboxCount()
        if sent > 0 && ctx.id == active?.id { refreshTick += 1 }
    }

    // MARK: new mail, for every account

    var notifyNewMail: Bool {
        get { UserDefaults.standard.bool(forKey: "notifyNewMail") }
        set { UserDefaults.standard.set(newValue, forKey: "notifyNewMail") }
    }

    /// `mail-changes` for every attached account, each from its own cursor (the first call only sets it): the unread
    /// counts move (the red number, the badge), and the new unseen messages of each INBOX raise a notification when
    /// asked -- the active account's on screen only when `notifyActive`.
    @discardableResult
    func checkMail(notifyActive: Bool, notifyOthers: Bool) async -> [AccountMail] {
        let activeNow = active?.id
        let (new, _) = await MultiPoll.run(accounts.map(\.id)) { id in
            guard let ctx = self.context(id) else { return [] }
            return await self.checkMail(ctx, notify: id == activeNow ? notifyActive : notifyOthers)
        }
        await updateBadge()
        return new
    }

    /// The background check and the tests: every account, every notification.
    @discardableResult
    func checkMail(notify: Bool) async -> [AccountMail] { await checkMail(notifyActive: notify, notifyOthers: notify) }

    /// One account's poll; its new unseen INBOX messages.
    @discardableResult
    func checkMail(_ ctx: AccountContext, notify: Bool) async -> [MailChange] {
        guard !ctx.checking, ctx.index.hasMailChanges || ctx.index.abilities.isEmpty else { return [] }
        ctx.checking = true
        defer { ctx.checking = false }
        let kept = ctx.cache.get(Cache.cursorKey, as: String.self)?.value
        guard let changes = try? await ctx.api.mailChanges(since: kept) else { return [] }
        if let c = changes.cursor { ctx.cache.put(Cache.cursorKey, c) }
        if let n = MailPoll.inboxUnseen(changes) {
            ctx.mail.noteInboxUnread(n)
            ctx.cache.put(Cache.inboxUnreadKey, n)
        }
        let new = MailPoll.newMessages(changes, hadCursor: kept != nil)
        if notify && notifyNewMail {
            // while the app asks for its Entry Code (or would by now) a notification says only that mail came
            if entry.asksNow { await Notifier.postPrivate(count: new.count, first: new[0], account: ctx) }
            else { for m in new.prefix(5) { await Notifier.post(m, account: ctx) } }
        }
        if !new.isEmpty && ctx.id == active?.id { refreshTick += 1 }
        return new
    }

    func scheduleBackgroundCheck() {
        guard phase == .signedIn else { return }
        let r = BGAppRefreshTaskRequest(identifier: AppConfig.mailCheckTask)
        r.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(r)
    }

    func cameToForeground() async {
        guard phase == .signedIn else { return }
        await chatModel()?.cameToForeground()
        // `-HearthNotifyOnForeground` (the UI tests): the foreground check raises the notification the background one would
        let testNotify = TestHooks.arguments.contains("-HearthNotifyOnForeground")
        await checkMail(notifyActive: testNotify, notifyOthers: true)
        await flushOutbox()
        refreshTick += 1
        startForegroundPoll()
        await scheduleAlarms()
    }

    func wentToBackground() {
        stopForegroundPoll()
        // chat locks when the app leaves the foreground: the keys in memory go (a daily/weekly unlock stays cached
        // for this boot); the background task keeps the app awake long enough to write the store
        let app = UIApplication.shared
        var bg = UIBackgroundTaskIdentifier.invalid
        bg = app.beginBackgroundTask { app.endBackgroundTask(bg) }
        let models = Array(chatModels.values)
        Task {
            for c in models { await c.lockForBackground() }
            app.endBackgroundTask(bg)
        }
    }

    // MARK: chat (0.13.0)

    /// The active account's chat (nil before its address is known).
    func chatModel() -> ChatModel? { active.flatMap { chatModel(for: $0) } }

    func chatModel(for ctx: AccountContext) -> ChatModel? {
        if let c = chatModels[ctx.id] { return c }
        guard ctx.address != nil else { return nil }
        let c = ChatModel(account: ctx, demo: TestHooks.arguments.contains("-HearthDemoChat"))
        c.app = self
        chatModels[ctx.id] = c
        return c
    }

    func chatUnreadChanged() { chatUnread = chatModel()?.unread ?? 0 }

    // MARK: the Entry Code (0.15.0)

    /// The gate's hooks, set once the model exists: chat closes in memory when the app is closed behind the code, and
    /// opens again by itself when the right code is typed; the realm's numbers come from the active account.
    func wireEntry() {
        entry.rulesSource = { [weak self] in self?.active?.entryCodeRules ?? EntryCodeRules() }
        entry.onClosed = { [weak self] in
            guard let self else { return }
            let models = Array(self.chatModels.values)
            Task { for c in models { await c.lockForBackground() } }
        }
        entry.onOpened = { [weak self] in
            guard let self else { return }
            Task {
                await Notifier.removePrivate()
                await self.chatModel()?.cameToForeground()
            }
        }
    }

    /// The first offer of an Entry Code: once after signing in (and once after the update for people who had the old lock), never
    /// over the code screen, and not in the UI tests that say `-HearthEntryOffer off`.
    var showEntryOffer: Bool {
        guard phase == .signedIn, entry.offerPending, !entry.hasCode, !entry.locked else { return false }
        let a = TestHooks.arguments
        if let i = a.firstIndex(of: "-HearthEntryOffer"), i + 1 < a.count, a[i + 1] == "off" { return false }
        return true
    }

    /// The hidden lock (a long press on the title).
    func hiddenLock() { entry.hiddenLock() }

    /// "Forgot it?": sign in again (the suite's own page, password and second factor; `prompt=login`), then the person
    /// chooses a new code. Nothing is lost: the account is the same one.
    func forgotEntryCode() async {
        guard let ctx = active else { return }
        entry.forgotError = nil
        entry.forgotBusy = true
        defer { entry.forgotBusy = false }
        // `-HearthEntryForgotDemo` (the UI tests): the sign-in answers at once
        let ok = TestHooks.arguments.contains("-HearthEntryForgotDemo")
            ? true : await signIn(domain: ctx.baseDomain, email: ctx.address, forceLogin: true)
        if ok { entry.choosingNew = true }
        else { entry.forgotError = signInError ?? String(localized: "You were not signed in again, so the Entry Code stays as it is.") }
    }

    /// Chat devices this phone gave up while the realm could not be told (Forget offline, an erase after wrong
    /// passcodes, an earlier install): tried again for every attached account; those of an account no longer attached
    /// are dropped (its tokens are gone with it).
    func retryChatRemovals() async {
        let attached = Set(accounts.map(\.id))
        PendingRemovalStore.replace { $0.filter { attached.contains($0.account) } }
        for ctx in accounts where PendingRemovalStore.load().contains(where: { $0.account == ctx.id }) {
            await chatModel(for: ctx)?.retryPendingRemovals()
        }
    }

    /// The background check of every account's chat while it is locked (it always is in the background): how many
    /// items wait, from the hint (device + cursor), with no ack and no decryption; one content-free notification
    /// ("New message") per new batch when the person turned chat notifications on.
    func checkChatLocked() async {
        await retryChatRemovals()
        guard UserDefaults.standard.bool(forKey: ChatModel.notifyKey) else { return }
        for ctx in accounts {
            guard let hint = ChatHintStore.load(account: ctx.id) else { continue }
            let check = LockedCheck(relay: RelayTransport(client: ctx.api.client))
            guard let r = try? await check.run(hint) else { continue }
            ChatHintStore.save(r.hint, account: ctx.id)
            if r.notify { await ChatNotifier.post(account: ctx.id) }
        }
    }

    /// While the app is open, every two minutes: the other accounts' counts and notifications stay current.
    private var foregroundPoll: Task<Void, Never>?
    private func startForegroundPoll() {
        guard foregroundPoll == nil, !accounts.isEmpty else { return }
        foregroundPoll = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(120))
                guard !Task.isCancelled, let self else { return }
                await self.checkMail(notifyActive: false, notifyOthers: true)
            }
        }
    }
    private func stopForegroundPoll() { foregroundPoll?.cancel(); foregroundPoll = nil }
}

/// Chat's one notification: "New message" -- never who wrote or what (the background check cannot know: it never
/// decrypts), its preview hidden on the lock screen too.
enum ChatNotifier {
    static let category = "chat"
    static func register() {
        let c = UNNotificationCategory(identifier: category, actions: [], intentIdentifiers: [],
                                       hiddenPreviewsBodyPlaceholder: String(localized: "New message"), options: [])
        UNUserNotificationCenter.current().setNotificationCategories([c])
    }
    static func post(account: String) async {
        let c = UNMutableNotificationContent()
        c.title = String(localized: "New message")
        c.categoryIdentifier = category
        c.threadIdentifier = "chat"
        c.interruptionLevel = .active
        c.sound = .default
        c.userInfo = ["kind": "chat", "account": account]
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "chat-\(account)", content: c, trigger: nil))
    }
}

enum Notifier {
    static func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    /// One new message: the sender, the subject, and the account it came to (the subtitle); a tap opens it there.
    @MainActor
    static func post(_ m: MailChange, account ctx: AccountContext) async {
        let route = MailNotificationRoute(account: ctx.id, mailbox: "INBOX", uid: m.uid)
        let c = UNMutableNotificationContent()
        c.title = Addresses.displayName(m.from)
        c.subtitle = ctx.label
        c.body = m.subject ?? ""
        c.sound = .default
        c.userInfo = route.userInfo
        c.threadIdentifier = "mail-\(ctx.id)"
        let r = UNNotificationRequest(identifier: route.identifier, content: c, trigger: nil)
        try? await UNUserNotificationCenter.current().add(r)
    }

    /// The Entry Code is being asked: no sender, no subject, no address -- "New mail", or how many. One per account, replaced
    /// by the next; a tap opens the app (which asks for the code first) at the first new message.
    @MainActor
    static func postPrivate(count: Int, first m: MailChange, account ctx: AccountContext) async {
        let route = MailNotificationRoute(account: ctx.id, mailbox: "INBOX", uid: m.uid)
        let c = UNMutableNotificationContent()
        c.title = EntryNotice.title
        c.body = EntryNotice.body(count: count)
        c.sound = .default
        c.userInfo = route.userInfo
        c.threadIdentifier = "mail-\(ctx.id)"
        let r = UNNotificationRequest(identifier: Self.privateIdentifier(ctx.id), content: c, trigger: nil)
        try? await UNUserNotificationCenter.current().add(r)
    }

    static func privateIdentifier(_ account: String) -> String { "mail-private-\(account)" }

    /// The private notifications, gone once the code was right (their "New mail" is read in the app now).
    static func removePrivate() async {
        let center = UNUserNotificationCenter.current()
        let shown = await center.deliveredNotifications().map(\.request.identifier).filter { $0.hasPrefix("mail-private-") }
        center.removeDeliveredNotifications(withIdentifiers: shown)
    }

    /// A detached account's notifications, shown or waiting, gone.
    static func remove(account: String) async {
        let center = UNUserNotificationCenter.current()
        let shown = await center.deliveredNotifications()
            .filter { ($0.request.content.userInfo["account"] as? String) == account }.map(\.request.identifier)
        center.removeDeliveredNotifications(withIdentifiers: shown)
        let waiting = await center.pendingNotificationRequests()
            .filter { ($0.content.userInfo["account"] as? String) == account || ($0.content.userInfo["alarmAccount"] as? String) == account }.map(\.identifier)
        center.removePendingNotificationRequests(withIdentifiers: waiting)
    }
}

/// `-HearthSimulateOffline` (the UI tests): every API call fails as a phone without a network does, so the lists come
/// from the device's copy and a message waits in the outbox.
final class OfflineURLProtocol: URLProtocol, @unchecked Sendable {
    static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [OfflineURLProtocol.self]
        return URLSession(configuration: c)
    }()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
    override func stopLoading() {}
}

/// What the invite box says after a press.
struct InviteOutcome: Equatable {
    let sent: Bool
    let words: String
    var link: String? = nil
}
