import SwiftUI
import UserNotifications
import HearthAPI
import HearthChat
import HearthChatKit

/// The words for a refusal of the store (no message text in any of them).
func chatWords(_ error: Error) -> String {
    if let e = error as? ChatError {
        switch e {
        case .Core(let reason): return StaleWords.coreReason(reason) ?? reason
        case .WrongDeviceKey, .OldFormat: return String(localized: "Chat on this phone cannot be opened.")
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
        /// Closed in memory (the app is in the background, or its Entry Code is being asked): it opens by itself, with
        /// nothing typed, when the app is let in.
        case closed
        /// Chat is open but its new identity waits for a second-factor code (`chat-identity-set` 403 `needs: code`).
        case needsCode(String)
        case open
        /// This phone was removed from the account's chat devices (or the relay refused it).
        case removed(String)
        case failed(String)
    }

    let accountId: String
    let engine: ChatEngine
    weak var app: AppModel?
    var phase: Phase = .loading
    var rows: [ConvRow] = []
    var unread = 0
    var live: LivePolicy.State = .offline
    var flash: String?
    /// Bumped after every change the engine reports (the thread on screen reads itself again).
    var tick = 0
    var lastArrived = 0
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

    // MARK: start (nothing is typed)

    /// The store's state decides the screen: first use, a reset, or chat -- opened by itself with this phone's device key.
    /// While the app's Entry Code is being asked, nothing opens.
    func start(index: AbilityIndex) async {
        // only where the suite lists its chat relay (an index not known yet: the one line, until it is)
        if !index.has("chat-changes") {
            phase = .unavailable(ChatView.comingWords); return
        }
        await retryPendingRemovals()
        if app?.entry.locked == true { phase = .closed; return }
        if engine.isOpen { await opened(); return }
        switch await engine.openStore() {
        case .mustReset:
            // an alpha store, a lost or another device key, a file changed outside the app: erased, never opened
            await resetRequired(queueRemoval: true)
        case .absent:
            let check = await engine.identityCheck()
            // a start the screen replaced (its task cancelled) says nothing: the newer start answers
            if Task.isCancelled { return }
            phase = .setup(check)
        case .open:
            // from before the strict setup (no epoch recorded with it), or the relay has reset chat since: erased
            if await engine.isOldAlphaStore() { await resetRequired(queueRemoval: true); return }
            if await engine.relayHasReset() { await resetRequired(queueRemoval: false); return }
            do { try await engine.open(); await opened() }
            catch { phase = phaseFor(error) ?? .failed(chatWords(error)) }
        }
    }

    /// A phase for an error that is no failure: a code asked.
    func phaseFor(_ error: Error) -> Phase? {
        if let c = error as? IdentityCodeNeeded { return .needsCode(c.reason) }
        return nil
    }

    /// Chat was reset (the relay said so, or this phone's store is an old one or cannot be opened): the store, the device's
    /// own key and everything recorded beside them are erased, and the reset screen leads into the setup (copy deck 9.5).
    func resetRequired(queueRemoval: Bool) async {
        guard !resetting, phase != .reset else { return }
        resetting = true
        defer { resetting = false }
        await stopLive()
        liveConn = nil
        await engine.resetLocal(queueRemoval: queueRemoval)
        rows = []; unread = 0
        app?.chatUnreadChanged()
        await retryPendingRemovals()
        phase = .reset
    }

    /// "Set up chat" on the reset screen: on to the setup.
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

    /// The device removals the realm has not taken yet, tried again (start, foreground, network back, background).
    var pendingRemovals = 0
    func retryPendingRemovals() async {
        pendingRemovals = await engine.retryPendingRemovals()
    }

    /// Ask again whether the account has chat elsewhere (the setup screen's "Check again").
    func checkIdentityAgain() async {
        phase = .setup(await engine.identityCheck())
    }

    /// First use: one button. The device key is made, the store opened with it, the device registered, its identity published.
    func create(label: String, replaceExisting: Bool) async throws {
        do {
            try await engine.create(label: label, replaceExisting: replaceExisting)
        } catch let e as APIError where e.status == 503 {
            phase = .unavailable(e.message); throw e
        } catch let c as IdentityCodeNeeded {
            // the store is made and open; the identity waits for the code
            phase = .needsCode(c.reason)
            return
        }
        await opened()
    }

    private func opened() async {
        phase = .open
        await refresh()
        startLive()
    }

    /// Whether the store is open in memory on this screen's account (chat, or chat waiting for its code).
    private var holdsOpenStore: Bool { if case .needsCode = phase { return true }; return phase == .open }

    /// The app left the foreground, or the Entry Code is being asked: the keys in memory go and the live connection closes.
    func lockForBackground() async {
        await stopLive()
        guard holdsOpenStore else { return }
        await engine.close()
        phase = .closed
    }

    /// Back in the foreground, or the Entry Code was right: chat opens again by itself (no typing), unless the code is
    /// still being asked.
    func cameToForeground() async {
        await retryPendingRemovals()
        if phase == .closed {
            if app?.entry.locked != true { await start(index: app?.index ?? .empty) }
        } else if phase == .open {
            await liveConn?.wake()
        }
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
        rows = []; unread = 0
        app?.chatUnreadChanged()
        await retryPendingRemovals()
        if !removedNow && pendingRemovals > 0 {
            flash = String(localized: "Chat on this phone was erased. The realm could not be reached, so this phone is still listed among your chat devices: it is removed as soon as the realm answers.")
        }
        phase = .setup(await engine.identityCheck())
    }

    /// "Start again" (Settings): chat forgotten on this phone and a new device made at once, with nothing typed.
    func startAgain() async {
        await forget()
        do { try await create(label: engine.deviceLabel, replaceExisting: true) }
        catch { flash = chatWords(error) }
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
