import SwiftUI
import UserNotifications
import HearthAPI
import HearthChat
import HearthChatKit

/// What the lock screen knows (the core's `LockStatus`, without a key or a passcode).
struct LockFacts: Equatable, Sendable {
    var kind: PasscodeKindChoice = .words
    var window: UnlockWindowChoice = .everyOpen
    var wipeAfter: Int = 0
    var failed: Int = 0
    var retryInMs: UInt64 = 0
    var resumable = false

    init() {}
    init(_ s: LockStatus) {
        kind = s.kind.map(PasscodeKindChoice.init) ?? .words
        window = s.window.map(UnlockWindowChoice.init) ?? .everyOpen
        wipeAfter = Int(s.wipeAfter); failed = Int(s.failed); retryInMs = s.retryInMs; resumable = s.resumable
    }
}

extension PasscodeKindChoice {
    init(_ k: PasscodeKind) { switch k { case .words: self = .words; case .pin: self = .pin; case .passphrase: self = .passphrase; case .animals: self = .animals } }
}

extension UnlockWindowChoice {
    init(_ w: UnlockWindow) { switch w { case .everyOpen: self = .everyOpen; case .daily: self = .daily; case .weekly: self = .weekly } }
    var core: UnlockWindow { switch self { case .everyOpen: .everyOpen; case .daily: .daily; case .weekly: .weekly } }
}

extension PasscodeEntry {
    /// The core's passcode (built for the one call, never kept).
    var core: Passcode {
        switch kind {
        case .words: .words(text: text)
        case .pin: .pin(digits: text.trimmingCharacters(in: .whitespaces))
        case .passphrase: .passphrase(text: text.precomposedStringWithCanonicalMapping)
        case .animals: .animals(picks: animals.bytes)
        }
    }
}

extension PasscodeLimits {
    /// The core's minimums for a phone (`passcodeRules()`).
    static var core: PasscodeLimits {
        let r = passcodeRules()
        return PasscodeLimits(minPin: Int(r.minPinDigits), minPassphrase: Int(r.minPassphraseChars), minAnimals: Int(r.minAnimals),
                              maxAnimals: Int(r.maxAnimals), freeAttempts: Int(r.freeAttempts), minWipeAfter: Int(r.minWipeAfter))
    }
}

func chatTampered(_ reason: String) -> Bool { reason.contains("changed outside the app") || reason.contains("tampered") }

/// The words for a refusal of the store (no message text in any of them).
func chatWords(_ error: Error) -> String {
    if let e = error as? ChatError {
        switch e {
        case .WrongPasscode: return String(localized: "That is not the passcode.")
        case .TooSoon(let ms): return String(localized: "Too many wrong passcodes: try again in \(WaitWords.duration(ms: ms)).")
        case .Wiped: return String(localized: "Too many wrong passcodes: chat on this phone was erased, as you had asked.")
        case .Locked, .NoSession, .WindowExpired, .RestartNeedsPasscode: return String(localized: "Chat is locked.")
        case .Passcode(let reason): return reason
        case .Core(let reason): return StaleWords.coreReason(reason) ?? reason
        case .Storage(let reason) where chatTampered(reason): return String(localized: "Chat on this phone was changed outside the app, so it is not opened.")
        case .IdentityChanged(let a): return String(localized: "\(a)\u{2019}s safety number changed: accept the new safety number first.")
        default: return e.localizedDescription
        }
    }
    if let e = error as? APIError, e.status == 413 || e.status == 429 { return RelayWords.say(e) }
    return userMessage(error)
}

/// Chat of one attached account, as the screens show it: the phase (not set up, locked, open), the conversations,
/// the live connection's state. One per account, kept by `AppModel` (the Chat tab's screens are built afresh at every
/// choice of the tab; this stays).
@MainActor
@Observable
final class ChatModel {
    enum Phase: Equatable {
        case loading
        /// Chat was reset on the realm (or this phone holds a store from the alpha): everything of chat on this phone is
        /// erased; the person sets chat up again (copy deck 9.5).
        case reset
        /// The realm has no chat relay (its index lists none, or it answers that chat is not open yet).
        case unavailable(String)
        /// First use; whether the account has chat elsewhere (`.unknown`: the realm could not say -- no setup then).
        case setup(IdentityCheck)
        case locked
        /// Chat is unlocked but its new identity waits for a second-factor code (`chat-identity-set` 403 `needs: code`).
        case needsCode(String)
        /// The store was changed outside the app (a MAC failed, an older copy put back): not opened.
        case tampered
        /// The store is here but its Keychain key is gone (restored from a backup, the Keychain reset): nothing here
        /// can be read; chat can be set up again.
        case unreadable
        case open
        /// This phone was removed from the account's chat devices (or the relay refused it).
        case removed(String)
        case failed(String)
    }

    let accountId: String
    let engine: ChatEngine
    weak var app: AppModel?
    var phase: Phase = .loading
    var lockFacts = LockFacts()
    var rows: [ConvRow] = []
    var unread = 0
    var live: LivePolicy.State = .offline
    var flash: String?
    /// Lock now was used (the lock screen says so).
    var manualLock = false
    /// Bumped after every change the engine reports (the thread on screen reads itself again).
    var tick = 0
    var lastArrived = 0
    /// Chat was just set up: "Chat is ready" (step 3) shows once before the conversations.
    var justSetUp = false
    private var resetting = false
    private var liveConn: LiveConnection?
    private var started = false

    init(account: AccountContext, demo: Bool) {
        accountId = account.id
        api = account.api
        baseDomain = account.baseDomain
        self.demo = demo
        let relay = RelayTransport(client: account.api.client)
        engine = ChatEngine(account: account.id, address: account.address ?? "", realm: account.baseDomain, relay: relay,
                            deviceLabel: ChatDeviceLabel.suggested(isPad: UIDevice.current.userInterfaceIdiom == .pad), demo: demo)
        engine.onChange = { [weak self] gids, arrived in
            Task { @MainActor in await self?.changed(gids, arrived) }
        }
        engine.onResetRequired = { [weak self] in
            Task { @MainActor in await self?.resetRequired(queueRemoval: false) }
        }
    }
    private let api: SuiteAPI
    let baseDomain: String
    let demo: Bool

    var address: String { engine.address }
    var requests: [ConvRow] { rows.filter(\.request) }
    var chats: [ConvRow] { rows.filter { !$0.request } }

    // MARK: start, the lock

    /// The store's state decides the screen: first use, the lock, or chat (within the unlock window: no passcode).
    func start(index: AbilityIndex) async {
        // only where the suite lists its chat relay (an index not known yet: the one line, until it is)
        if !index.has("chat-changes") {
            phase = .unavailable(ChatView.comingWords); return
        }
        await retryPendingRemovals()
        if engine.unlocked { await opened(); return }
        do {
            let s = try await engine.status()
            lockFacts = LockFacts(s)
            if s.exists {
                // from before the strict setup (no epoch recorded with it), or the relay has reset chat since: erased
                if await engine.isOldAlphaStore() { await resetRequired(queueRemoval: true); return }
                if await engine.relayHasReset() { await resetRequired(queueRemoval: false); return }
            }
            if !s.exists {
                let check = await engine.identityCheck()
                // a start the screen replaced (its task cancelled) says nothing: the newer start answers
                if Task.isCancelled { return }
                phase = .setup(check)
                return
            }
            if s.resumable && !manualLock {
                do { try await engine.resume(); await opened(); return }
                catch { if let p = phaseFor(error) { phase = p; return } /* else the passcode */ }
            }
            phase = .locked
        } catch {
            phase = phaseFor(error) ?? .failed(chatWords(error))
        }
    }

    /// A phase for an error that is no wrong passcode: the key gone, the store changed outside the app, a code asked.
    func phaseFor(_ error: Error) -> Phase? {
        if let e = error as? ChatError, Self.keyGone(e) { return .unreadable }
        if case ChatError.Storage(let reason)? = error as? ChatError, chatTampered(reason) { return .tampered }
        if let c = error as? IdentityCodeNeeded { return .needsCode(c.reason) }
        return nil
    }

    /// Chat was reset (the relay said so, or this phone's store is an alpha one): the store, the device's own secret and
    /// everything recorded beside them are erased, and the reset screen leads into the strict setup (copy deck 9.5).
    func resetRequired(queueRemoval: Bool) async {
        guard !resetting, phase != .reset else { return }
        resetting = true
        defer { resetting = false }
        await stopLive()
        liveConn = nil
        await engine.resetLocal(queueRemoval: queueRemoval)
        rows = []; unread = 0; manualLock = false; justSetUp = false
        app?.chatUnreadChanged()
        await retryPendingRemovals()
        phase = .reset
    }

    /// "Set up chat" on the reset screen: on to the strict setup.
    func startSetupAfterReset() async {
        phase = .setup(await engine.identityCheck())
    }

    /// The identity sent again with the person's second-factor code.
    func publishWithCode(_ code: String) async throws {
        do {
            try await engine.publishIdentity(code: code)
        } catch let c as IdentityCodeNeeded {
            phase = .needsCode(c.reason); throw c
        }
        await opened()
    }

    /// The core's answer when the device secret cannot be had because it is gone (not a wrong passcode).
    static func keyGone(_ e: ChatError) -> Bool {
        if case .Platform(let reason) = e { return reason.contains(EnclaveSecret.goneReason) }
        return false
    }

    /// The device removals the realm has not taken yet, tried again (start, foreground, network back, background).
    var pendingRemovals = 0
    func retryPendingRemovals() async {
        pendingRemovals = await engine.retryPendingRemovals()
    }

    /// "Set chat up again" from the unreadable screen.
    func dropUnreadable() async {
        await engine.dropUnreadableStore()
        await retryPendingRemovals()
        phase = .setup(await engine.identityCheck())
    }

    /// Ask again whether the account has chat elsewhere (the setup screen's "Check again").
    func checkIdentityAgain() async {
        phase = .setup(await engine.identityCheck())
    }

    func readLockFacts() async {
        if let s = try? await engine.status() { lockFacts = LockFacts(s) }
    }

    /// First use: the passcode, the window, the wipe; the device registered and its identity published.
    func create(_ entry: PasscodeEntry, window: UnlockWindowChoice, wipeAfter: Int, label: String, replaceExisting: Bool) async throws {
        do {
            try await engine.create(passcode: entry.core, window: window.core, wipeAfter: UInt32(wipeAfter), label: label, replaceExisting: replaceExisting)
        } catch let e as APIError where e.status == 503 {
            phase = .unavailable(e.message); throw e
        } catch let c as IdentityCodeNeeded {
            // the store is made and unlocked; the identity waits for the code
            await readLockFacts()
            justSetUp = true
            phase = .needsCode(c.reason)
            return
        }
        await readLockFacts()
        justSetUp = true
        await opened()
    }

    func unlock(_ entry: PasscodeEntry) async throws {
        do {
            try await engine.unlock(entry.core)
        } catch ChatError.Wiped {
            flash = chatWords(ChatError.Wiped)
            await retryPendingRemovals()
            phase = .setup(await engine.identityCheck())
            return
        } catch {
            if let p = phaseFor(error) { phase = p; await readLockFacts(); return }
            await readLockFacts()
            throw error
        }
        manualLock = false
        await readLockFacts()
        await opened()
    }

    private func opened() async {
        phase = .open
        await refresh()
        startLive()
    }

    /// The app left the foreground: the keys in memory go (a daily/weekly unlock stays cached for this boot).
    func lockForBackground() async {
        await stopLive()
        guard phase == .open else { return }
        await engine.lock()
        phase = .locked
        await readLockFacts()
    }

    /// Back in the foreground: within the window, open without the passcode; else the lock screen stays.
    func cameToForeground() async {
        await retryPendingRemovals()
        if phase == .locked && !manualLock {
            await readLockFacts()
            if lockFacts.resumable {
                do { try await engine.resume(); await opened() } catch { if let p = phaseFor(error) { phase = p } }
            }
        } else if phase == .open {
            await liveConn?.wake()
        }
    }

    func lockNow() async {
        await stopLive()
        await engine.lockHard()
        manualLock = true
        phase = .locked
        await readLockFacts()
    }

    // MARK: the live connection

    private func startLive() {
        guard liveConn == nil else { Task { await liveConn?.start() }; return }
        let driver = ChatLiveDriver(engine: engine, client: api.client, baseDomain: baseDomain, model: self)
        let c = LiveConnection(driver: driver, pollOnly: demo)
        liveConn = c
        Task { await c.start() }
    }

    private func stopLive() async {
        if let c = liveConn { await c.stop() }
        live = .offline
    }

    /// The network changed (NWPathMonitor): catch up and reopen at once; pending device removals tried again.
    func networkChanged() { Task { await liveConn?.wake(); await retryPendingRemovals() } }

    fileprivate func liveState(_ s: LivePolicy.State) { live = s }

    fileprivate func refusedByRelay(_ status: Int) {
        if status == 403 {
            phase = .removed(String(localized: "This phone was removed from your account\u{2019}s chat devices, so nothing more reaches it. To chat here again, forget chat on this phone and set it up anew."))
        }
    }

    // MARK: the lists

    func refresh() async {
        rows = await engine.conversations()
        unread = await engine.unreadTotal()
        app?.chatUnreadChanged()
    }

    private func changed(_ gids: Set<String>, _ arrived: Int) async {
        tick += 1
        if arrived > 0 { lastArrived += arrived }
        await refresh()
    }

    func syncNow() async {
        do { try await engine.catchUp() } catch { flash = chatWords(error) }
        await refresh()
    }

    /// Chat forgotten on this phone (Settings, or after a removal).
    func forget() async {
        await stopLive()
        liveConn = nil
        let removedNow = await engine.forget()
        rows = []; unread = 0; manualLock = false
        app?.chatUnreadChanged()
        await retryPendingRemovals()
        if !removedNow && pendingRemovals > 0 {
            flash = String(localized: "Chat on this phone was erased. The realm could not be reached, so this phone is still listed among your chat devices: it is removed as soon as the realm answers.")
        }
        phase = .setup(await engine.identityCheck())
    }

    // MARK: notifications (content-free)

    static let notifyKey = "chatNotify"
    var notify: Bool {
        get { UserDefaults.standard.bool(forKey: Self.notifyKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.notifyKey) }
    }
}

/// The live connection's side in the app: the WebSocket at chat.<bd>/api/live (bearer token + X-Hearth-Device), the
/// long poll and the catch-up through the engine, the state to the screen.
struct ChatLiveDriver: LiveDriver {
    let engine: ChatEngine
    let client: HearthClient
    let baseDomain: String
    weak var model: ChatModel?

    init(engine: ChatEngine, client: HearthClient, baseDomain: String, model: ChatModel) {
        self.engine = engine; self.client = client; self.baseDomain = baseDomain; self.model = model
    }

    func openSocket() async throws -> any LiveSocket {
        guard let d = engine.deviceId else { throw ChatError.Locked }
        var c = URLComponents()
        c.scheme = "wss"; c.host = "chat.\(baseDomain)"; c.path = "/api/live"
        c.queryItems = [URLQueryItem(name: "since", value: await engine.currentCursor())]
        guard let url = c.url else { throw URLError(.badURL) }
        var r = URLRequest(url: url)
        r.setValue(d, forHTTPHeaderField: "X-Hearth-Device")
        r.setValue("Hearth-iOS/\(AppConfig.version)", forHTTPHeaderField: "User-Agent")
        let token = try await client.bearerToken()
        if let token { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        r.timeoutInterval = 300           // the watchdog (60 s without a frame) decides, not URLSession's idle timeout
        let task = URLSession.shared.webSocketTask(with: r)
        task.maximumMessageSize = 8 << 20
        task.resume()
        // open = the relay's first frame (`hello`) came: it sends it at once after the handshake
        do {
            let first = try await withThrowingTaskGroup(of: URLSessionWebSocketTask.Message?.self) { g in
                g.addTask { try await task.receive() }
                g.addTask { try await Task.sleep(for: .seconds(20)); task.cancel(with: .goingAway, reason: nil); return nil }
                let m = try await g.next() ?? nil
                g.cancelAll()
                return m
            }
            guard first != nil else { throw URLError(.timedOut) }
        } catch {
            let status = (task.response as? HTTPURLResponse)?.statusCode ?? 0
            task.cancel(with: .goingAway, reason: nil)
            if status == 401 { _ = await client.refreshedToken(after: token) }
            if status == 403 { throw APIError(status: 403, message: "this device may not chat") }
            throw error
        }
        return WebSocket(task: task)
    }

    func catchUp() async throws { try await engine.catchUp() }
    func longPoll() async throws { try await engine.longPollOnce() }
    func ingestFrame(_ text: String) async throws { try await engine.ingestFrame(text) }
    func stateChanged(_ state: LivePolicy.State) async { await MainActor.run { model?.liveState(state) } }
    func refused(_ status: Int) async { await MainActor.run { model?.refusedByRelay(status) } }
}

/// One URLSessionWebSocketTask as a `LiveSocket`: text frames; a close says its code.
final class WebSocket: LiveSocket, @unchecked Sendable {
    let task: URLSessionWebSocketTask
    init(task: URLSessionWebSocketTask) { self.task = task }
    func receive() async throws -> String {
        do {
            switch try await task.receive() {
            case .string(let s): return s
            case .data(let d): return String(decoding: d, as: UTF8.self)
            @unknown default: return "{}"
            }
        } catch {
            throw LiveClosed(code: task.closeCode.rawValue == 0 ? 1006 : task.closeCode.rawValue)
        }
    }
    func close() { task.cancel(with: .normalClosure, reason: nil) }
}

extension ChatEngine {
    func currentCursor() async -> String { cursorForLive }
}
