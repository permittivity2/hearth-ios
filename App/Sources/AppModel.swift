import SwiftUI
import Network
import UserNotifications
import BackgroundTasks
import LocalAuthentication
import HearthAPI
import HearthAuth
import HearthCache

/// The app's state: signed out (the onboarding), or one session of one suite with its API, its index, the copy on
/// the device and the outbox. One instance, made by `HearthApp`, handed to every screen through the environment.
@MainActor
@Observable
final class AppModel {
    enum Phase: Equatable { case starting, signedOut, signedIn }

    private(set) var phase: Phase = .starting
    private(set) var api: SuiteAPI?
    private(set) var index: AbilityIndex = .empty
    private(set) var account: Account?
    private(set) var baseDomain: String?
    var signInError: String?
    var signingIn = false
    /// The suite and address a connect link (or a scanned QR) gave the onboarding.
    var connect: ConnectLink?
    var online = true
    var outboxCount = 0
    var lastOutboxError: String?
    /// Bumped when a list should be asked again (an outbox round sent something, the app came back).
    var refreshTick = 0
    /// The folders, their counts and the headers on screen, with the changes in flight (`MailStore.swift`).
    var mail = MailState()
    /// A change the suite refused and the app put back, in words (shown over the mail list).
    var mailNotice: String?
    /// Light, dark or as the system is (Settings).
    var appearance: Appearance = Appearance(stored: UserDefaults.standard.string(forKey: Appearance.key)) {
        didSet { UserDefaults.standard.set(appearance.rawValue, forKey: Appearance.key) }
    }
    /// The sign-in sheet: private (no Safari cookies, no system alert) or shared with Safari (`WebSignIn`).
    var signInMode: SignInMode = SignInMode(stored: UserDefaults.standard.string(forKey: SignInMode.key)) {
        didSet { UserDefaults.standard.set(signInMode.rawValue, forKey: SignInMode.key) }
    }

    let cache: Cache
    let sessions: SessionManager
    let endpoints = OAuthEndpoints()
    let lock = AppLock()
    private let sessionStore: SessionStore
    private let monitor = NWPathMonitor()
    private var webSignIn: WebSignIn?

    init() {
        let keychain = KeychainStore(service: AppConfig.bundleId + ".session")
        sessionStore = SessionStore(store: keychain)
        // the copy on the device; an in-memory one when the store cannot open (it is only a copy)
        cache = (try? Cache()) ?? (try! Cache(inMemory: true))
        // `-HearthResetState` (the UI tests): a fresh install's state -- before the session manager reads the Keychain
        if ProcessInfo.processInfo.arguments.contains("-HearthResetState") {
            sessionStore.clearSession()
            cache.clearAll()
            UserDefaults.standard.removeObject(forKey: "lockEnabled")
            UserDefaults.standard.removeObject(forKey: "notifyNewMail")
            UserDefaults.standard.removeObject(forKey: Appearance.key)
            UserDefaults.standard.removeObject(forKey: SignInMode.key)
        }
        // `-HearthAppearance light|dark|system` and `-HearthSignInMode private|safari` (the UI tests)
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-HearthAppearance"), i + 1 < args.count, let a = Appearance(rawValue: args[i + 1]) {
            UserDefaults.standard.set(a.rawValue, forKey: Appearance.key)
        }
        if let i = args.firstIndex(of: "-HearthSignInMode"), i + 1 < args.count, let m = SignInMode(rawValue: args[i + 1]) {
            UserDefaults.standard.set(m.rawValue, forKey: SignInMode.key)
        }
        appearance = Appearance(stored: UserDefaults.standard.string(forKey: Appearance.key))
        signInMode = SignInMode(stored: UserDefaults.standard.string(forKey: SignInMode.key))
        sessions = SessionManager(store: sessionStore, endpoints: endpoints)
        monitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                guard let self else { return }
                let was = self.online
                self.online = path.status == .satisfied
                if self.online && !was { await self.flushOutbox() }
            }
        }
        monitor.start(queue: DispatchQueue(label: "hearth.network"))
    }

    // MARK: start

    func start() async {
        await sessions.setOnSignedOut { [weak self] in await self?.signedOutByServer() }
        guard let s = await sessions.session, let suite = try? Suite.of(s.baseDomain) else {
            phase = .signedOut
            return
        }
        enter(suite: suite)
        index = cache.get(Cache.indexKey, as: AbilityIndex.self)?.value ?? .empty
        account = cache.get(Cache.accountKey, as: Account.self)?.value
        phase = .signedIn
        lock.lockOnColdStart()
        if ProcessInfo.processInfo.arguments.contains("-HearthNotifyOnForeground") {
            notifyNewMail = true
            _ = await Notifier.requestPermission()
        }
        await refreshIndex()
        await flushOutbox()
        // the poll's bookmark: the first check only sets the cursor
        if cache.get(Cache.cursorKey, as: String.self) == nil { await checkMail(notify: false) }
    }

    private func enter(suite: Suite) {
        baseDomain = suite.baseDomain
        let session: URLSession = ProcessInfo.processInfo.arguments.contains("-HearthSimulateOffline") ? OfflineURLProtocol.session : .shared
        api = SuiteAPI(client: HearthClient(suite: suite, tokens: sessions, session: session, userAgent: "Hearth-iOS/\(AppConfig.version)"))
    }

    func refreshIndex() async {
        guard let api else { return }
        if let i = try? await api.index() { index = i; cache.put(Cache.indexKey, i) }
        if let a = try? await api.account() { account = a; cache.put(Cache.accountKey, a) }
    }

    // MARK: sign-in

    /// Discovery, registration (once per suite), the login in the web sheet, the code exchange, the index.
    func signIn(domain: String, email: String?) async {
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
            let request = AuthorizationRequest(oauth: found.oauth, suite: suite, clientId: clientId, redirectUri: redirect, loginHint: hint)
            let web = WebSignIn(ephemeral: signInMode == .private)
            webSignIn = web
            guard let callback = try await web.run(request) else {
                // closed without an answer: perhaps the login did not know this app any more (its client removed
                // at the suite); the next attempt registers it again
                sessionStore.forgetClientId(for: suite.baseDomain, redirect: redirect)
                return
            }
            switch request.parse(callback: callback) {
            case .denied(let why):
                signInError = why
            case .code(let code):
                let tokens = try await endpoints.exchange(found.oauth, clientId: clientId, code: code, verifier: request.pkce.verifier, redirectUri: redirect)
                let session = StoredSession(baseDomain: suite.baseDomain, email: hint, clientId: clientId, oauth: found.oauth,
                                            tokens: TokenSet.from(tokens, now: Date().timeIntervalSince1970))
                try await sessions.signIn(session)
                cache.clearAll()
                enter(suite: suite)
                await refreshIndex()
                connect = nil
                lock.afterSignIn()
                phase = .signedIn
            }
        } catch {
            signInError = userMessage(error)
        }
    }

    /// Sign out: the tokens revoked at the suite, the copy and the outbox gone.
    func signOut() async {
        await sessions.revokeAndSignOut()
        clearLocal()
    }

    private func signedOutByServer() async {
        // the refresh was refused: the app was disconnected, or its client removed; register afresh next time
        if let bd = baseDomain { sessionStore.forgetClientId(for: bd, redirect: AppConfig.redirectURI) }
        clearLocal()
        signInError = String(localized: "The suite signed this app out (it was disconnected on the account page, or the sign-in aged out). Sign in again.")
    }

    private func clearLocal() {
        cache.clearAll()
        api = nil
        mail = MailState()
        mailNotice = nil
        Task { await updateBadge() }
        index = .empty
        account = nil
        outboxCount = 0
        phase = .signedOut
    }

    // MARK: links

    func handle(url: URL) {
        if let link = ConnectLink.parse(url) {
            connect = link
            if phase == .signedIn, link.baseDomain != baseDomain {
                signInError = String(localized: "That link is for \(link.baseDomain); sign out first to connect to another suite.")
            }
        }
    }

    // MARK: outbox

    func refreshOutboxCount() {
        let box = cache.outbox()
        outboxCount = box.count
        lastOutboxError = box.last(where: { $0.lastError != nil })?.lastError
    }

    private var flushing = false

    /// One round at a time: the start, the network's return and the foreground may all ask at once.
    func flushOutbox() async {
        guard let api, !flushing else { return }
        flushing = true
        defer { flushing = false }
        let index = self.index
        let sender = OutboxSender(cache: cache) { request, files, draftUid in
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
        refreshOutboxCount()
        if sent > 0 { refreshTick += 1 }
    }

    // MARK: new mail

    var notifyNewMail: Bool {
        get { UserDefaults.standard.bool(forKey: "notifyNewMail") }
        set { UserDefaults.standard.set(newValue, forKey: "notifyNewMail") }
    }

    /// `mail-changes` from the kept cursor (the first call only sets it); returns the new unseen messages of INBOX
    /// and raises a local notification for each when asked.
    @discardableResult
    func checkMail(notify: Bool) async -> [MailChange] {
        guard let api, index.hasMailChanges || index.abilities.isEmpty else { return [] }
        let kept = cache.get(Cache.cursorKey, as: String.self)?.value
        guard let changes = try? await api.mailChanges(since: kept) else { return [] }
        if let c = changes.cursor { cache.put(Cache.cursorKey, c) }
        let new = MailPoll.newMessages(changes, hadCursor: kept != nil)
        if notify && notifyNewMail {
            for m in new.prefix(5) { await Notifier.post(m) }
        }
        if !new.isEmpty { refreshTick += 1 }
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
        // `-HearthNotifyOnForeground` (the UI tests): the foreground check raises the notification the background one would
        await checkMail(notify: ProcessInfo.processInfo.arguments.contains("-HearthNotifyOnForeground"))
        await flushOutbox()
        refreshTick += 1
    }
}

enum Notifier {
    static func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    static func post(_ m: MailChange) async {
        let c = UNMutableNotificationContent()
        c.title = Addresses.displayName(m.from)
        c.body = m.subject ?? ""
        c.sound = .default
        c.userInfo = ["mailbox": "INBOX", "uid": m.uid]
        c.threadIdentifier = "mail"
        let r = UNNotificationRequest(identifier: "mail-\(m.uid)", content: c, trigger: nil)
        try? await UNUserNotificationCenter.current().add(r)
    }
}

/// The lock: Face ID / Touch ID / the passcode (`LocalAuthentication`), on by default after the first sign-in, asked
/// on a cold start and after five minutes away. A device with no passcode cannot lock; Settings says so.
@MainActor
@Observable
final class AppLock {
    var locked = false
    var failure: String?
    private var wentAway: Date?
    static let awayLimit: TimeInterval = 5 * 60

    /// `-HearthLock on|off` (the UI tests) wins over the setting for one launch.
    private let override: Bool? = {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: "-HearthLock"), i + 1 < a.count else { return nil }
        return a[i + 1] == "on"
    }()

    var enabled: Bool {
        get { override ?? (UserDefaults.standard.object(forKey: "lockEnabled") as? Bool ?? true) }
        set { UserDefaults.standard.set(newValue, forKey: "lockEnabled"); if !newValue { locked = false } }
    }

    var available: Bool { LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) }

    var biometryName: String {
        let c = LAContext()
        _ = c.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
        switch c.biometryType {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        case .opticID: return "Optic ID"
        default: return String(localized: "the passcode")
        }
    }

    func lockOnColdStart() { if enabled && available { locked = true } }
    func afterSignIn() { wentAway = nil }
    func wentToBackground() { wentAway = Date() }

    func cameBack() {
        if let w = wentAway, enabled, available, Date().timeIntervalSince(w) >= Self.awayLimit { locked = true }
        wentAway = nil
    }

    /// Whether a background spell of `seconds` locks (for the tests).
    static func shouldLock(enabled: Bool, available: Bool, away seconds: TimeInterval) -> Bool {
        enabled && available && seconds >= awayLimit
    }

    func unlock() async {
        failure = nil
        let c = LAContext()
        do {
            if try await c.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: String(localized: "Unlock \(AppConfig.appName)")) {
                locked = false
            }
        } catch {
            failure = error.localizedDescription
            if !available { locked = false }
        }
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
