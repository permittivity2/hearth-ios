import Foundation
import HearthAPI
import HearthChat
import HearthChatKit

/// One conversation as the list shows it.
struct ConvRow: Identifiable, Hashable, Sendable {
    var id: String { gid }
    var gid: String
    var title: String
    var named: Bool
    var request: Bool
    var active: Bool
    var people: [String]
    var others: [String]
    var unread: Int
    var lastTs: Double
    var preview: String
    var previewMine: Bool
    var group: Bool
    var changed: Bool
    var inviter: String?
    /// Accounts with old devices still in the conversation (`Conversation.staleDevices`, hearth-chat-core 0.1.1).
    var staleAccounts: [String] = []
    /// Their signed device lists' versions as this phone has them (shown beside Remove old devices).
    var staleVersions: [String: UInt64] = [:]
    /// Another copy of this conversation offered and waiting for the person (`pendingReplacements`, 0.1.2).
    var offer: ReplaceOffer?
}

struct ReplaceOffer: Hashable, Sendable {
    var inviter: String
    var offered: [String]
    var previous: [String]
}

/// One line of a thread as the screen shows it.
struct ThreadLine: Identifiable, Hashable, Sendable {
    struct Quote: Hashable, Sendable { var from: String; var text: String }
    struct Reaction: Hashable, Sendable { var emoji: String; var people: [String]; var mine: Bool }
    var id: String
    var ts: Double
    var from: String?
    var mine: Bool
    var kind: String
    var text: String?
    var deleted: Bool
    var edited: Bool
    var state: StoredMessage.State?
    var error: String?
    var quote: Quote?
    var reactions: [Reaction]
}

struct ThreadSnapshot: Sendable, Hashable {
    var conv: ConvRow
    var lines: [ThreadLine]
    /// The other people: verified, safety number changed.
    var verified: [String: Bool]
    var changed: [String: Bool]
}

struct SafetyFacts: Sendable, Hashable {
    var address: String
    var number: String
    var groups: [String]
    var qr: String
    var verified: Bool
    var changed: Bool
    var devices: [String]
}

struct ChatSearchHit: Identifiable, Hashable, Sendable {
    var id: String
    var gid: String
    var ts: Double
    var from: String?
    var text: String
}

/// What the engine says in words when something cannot be done (shown as it is).
/// `chat-identity-set` asked for a second-factor code (403 `needs: code`): missing, wrong, reused or expired.
struct IdentityCodeNeeded: LocalizedError, Sendable {
    let reason: String
    let message: String
    var errorDescription: String? { RelayWords.codeWords(reason) }
}

struct ChatProblem: LocalizedError, Sendable {
    let words: String
    init(_ w: String) { words = w }
    var errorDescription: String? { words }
}

/// One operation at a time over the store and the MLS state (the web client's `run()`): two awaits never interleave.
actor ChatGate {
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func acquire() async {
        if !busy { busy = true; return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func release() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
    }
}

/// Where the relay transport's reset signal goes (set by the model).
final class ResetSink: @unchecked Sendable {
    private let lock = NSLock()
    private var _handler: (@Sendable () -> Void)?
    var handler: (@Sendable () -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return _handler }
        set { lock.lock(); _handler = newValue; lock.unlock() }
    }
    func fire() { handler?() }
}

/// One device of the account on this phone, around hearth-chat-core (`ChatClient`, the MLS device) and its encrypted
/// store (`ChatStore`) -- the twin of the web client's `engine.js`, with the same records (`ChatNS`) and the same
/// words. Every value it keeps -- the MLS state, the cursor, the conversations' names and previews, every message, the
/// reactions, the verified marks, the search index -- is in the store, encrypted under a data key wrapped by
/// Argon2id(the Hearth passcode) mixed with `EnclaveSecret`. Nothing is logged; no text leaves but to the screen.
///
/// The core's calls block (Argon2id at unlock about a quarter of a second): the engine is no main-actor type, its
/// methods run on the concurrency pool, serialised by `ChatGate`.
final class ChatEngine: @unchecked Sendable {
    let account: String
    let address: String
    let relay: any ChatTransport
    let demo: Bool
    private let gate = ChatGate()
    private var store: ChatStore?
    private var client: ChatClient?
    private var me: ChatMe?
    private var cursorValue = ""
    private var pending: [ChatEvent] = []
    private var pendingErrors: [IngestError] = []
    private var commitFor = Set<String>()
    private(set) var viewing: String?
    /// Called after a change the screens show: the conversations touched, how many new messages arrived.
    var onChange: (@Sendable (_ gids: Set<String>, _ arrived: Int) -> Void)?
    static let keyPackages: UInt32 = 30
    static let refillBelow = 20

    /// The name this phone suggests for itself at first use ("iPhone", "iPad").
    let deviceLabel: String
    /// Everything of chat this account keeps in the Keychain beside the store: the device secret (and its enclave key),
    /// the cached unlock's session secret, the rollback floor. (The hint and the pending removals are kept apart.)
    static func eraseKeychain(_ account: String) {
        ChatEpochStore.remove(account: account)
        EnclaveSecret.erase(account: account)
        KeychainSessionKeys.erase(account: account)
        KeychainRollbackFloor.erase(account: account)
    }

    /// The realm (its base domain), for a pending removal.
    let realm: String
    let secret: EnclaveSecret

    init(account: String, address: String, realm: String, relay: any ChatTransport, deviceLabel: String, demo: Bool = false) {
        self.account = account
        self.realm = realm
        self.secret = EnclaveSecret(account: account)
        self.deviceLabel = deviceLabel
        self.address = ChatRecords.normalize(address)
        let sink = ResetSink()
        self.resetSink = sink
        self.relay = ResetWatchingTransport(relay) { [account] signal in
            // the device decides: only a set-up device (one with a recorded epoch) is reset by the relay's words
            if ResetRule.mustReset(recorded: ChatEpochStore.load(account: account), signal) { sink.fire() }
        }
        self.demo = demo
    }

    /// Called (from any thread) when the relay says chat was reset: the model erases and shows the screen.
    private let resetSink: ResetSink
    var onResetRequired: (@Sendable () -> Void)? {
        get { resetSink.handler }
        set { resetSink.handler = newValue }
    }

    var deviceId: String? { me?.deviceId }
    /// The cursor the live connection resumes from.
    var cursorForLive: String { cursorValue }

    private func op<T>(_ body: () async throws -> T) async throws -> T {
        await gate.acquire()
        do { let r = try await body(); await gate.release(); return r } catch { await gate.release(); throw error }
    }

    private var now: Double { Date().timeIntervalSince1970 * 1000 }

    // MARK: the store

    private func theStore() throws -> ChatStore {
        if let s = store { return s }
        let path = try ChatFiles.storePath(account: account)
        let s = try ChatStore.open(path: path, secret: secret, boot: AppleBootId())
        // 0.1.2: the daily/weekly window's session secret in the Keychain (per boot, until the window ends), and the
        // highest generation seen (an older store file is refused)
        try s.setSessionKeys(keys: KeychainSessionKeys(account: account))
        try s.setRollbackFloor(floor: KeychainRollbackFloor(account: account))
        store = s
        return s
    }

    func status() async throws -> LockStatus {
        try await op { try theStore().status() }
    }

    var unlocked: Bool { client != nil && ((try? store?.isLocked()) == false) }

    private func flushed() throws {
        guard let s = store else { return }
        if let c = client { try s.saveClient(client: c) } else { try s.flush() }
        ChatFiles.protect(account: account)
    }

    private func putJ<T: Encodable>(_ ns: String, _ key: String, _ v: T) throws { try theStore().put(ns: ns, key: key, value: ChatRecords.encode(v)) }
    private func getJ<T: Decodable>(_ t: T.Type, _ ns: String, _ key: String) -> T? { ChatRecords.decode(t, try? store?.get(ns: ns, key: key)) }
    private func keysOf(_ ns: String) -> [String] { (try? store?.keys(ns: ns)) ?? [] }
    private func del(_ ns: String, _ key: String) { try? store?.delete(ns: ns, key: key) }

    // MARK: first use

    /// Whether the account has a chat identity already (another browser or app made one): yes, no (a 404 only), or
    /// unknown (any other failure: first use waits).
    func identityCheck() async -> IdentityCheck { await IdentityCheck.run(relay: relay, address: address) }

    /// First use. Asked again here, whatever the screen showed: an unknown answer stops it, an existing identity is
    /// replaced only when the person said so (`replaceExisting`).
    func create(passcode: Passcode, window: UnlockWindow, wipeAfter: UInt32, label: String, replaceExisting: Bool) async throws {
        try await op {
            let s = try theStore()
            if try s.exists() { throw ChatProblem("A chat store exists on this phone already.") }
            switch await identityCheck() {
            case .unknown: throw ChatProblem(IdentityCheck.unknownWords)
            case .exists where !replaceExisting:
                throw ChatProblem("Your account already has chat on another browser or app: tick \u{201C}I understand: start a new chat identity here\u{201D} first.")
            default: break
            }
            // the relay's reset epoch, read before anything is made here: a store is recorded with it at once (a setup
            // that stops half-way is resumed, never taken for an alpha store)
            let epoch = try await SetupEpoch.read(relay: relay) ?? 0
            // what an earlier install left in the Keychain (it outlives the app): its device is removed from the
            // realm (retried until it answers), its hint goes, and the new store gets a fresh secret
            if let old = ChatHintStore.load(account: account) {
                PendingRemovalStore.add(PendingRemoval(account: account, realm: realm, device: old.device))
                ChatHintStore.remove(account: account)
            }
            Self.eraseKeychain(account)
            try secret.creating { try s.create(passcode: passcode, window: window, wipeAfter: wipeAfter) }
            ChatEpochStore.save(epoch, account: account)
            ChatFiles.protect(account: account)
            try await register(label: label)
        }
    }

    /// The server half of first use (again after a failure: the store knows how far it got).
    private func register(label: String, code: String? = nil) async throws {
        var m = getJ(ChatMe.self, ChatNS.state, "me")
        if m == nil {
            let epoch = ChatEpochStore.load(account: account) ?? 0
            let body = ResetRule.deviceAddBody(label: label, kind: "ios", setupEpoch: epoch > 0 ? epoch : nil)
            let d = RelayJSON.object(try await relay.call("POST", "/devices", body: body))
            guard let id = d["device_id"] as? String else { throw ChatProblem("The realm did not give this phone a chat device.") }
            m = ChatMe(address: address, deviceId: id, label: label)
            try putJ(ChatNS.state, "me", m!)
            try flushed()
        }
        guard var mine = m else { return }
        me = mine
        if client == nil { client = try theStore().loadClient() ?? ChatClient(address: address, deviceId: mine.deviceId) }
        guard let c = client else { return }
        if !mine.published {
            if mine.identity == nil {
                mine.identity = try c.createIdentity(kind: "ios", label: mine.label)
                try putJ(ChatNS.state, "me", mine)
                try flushed()
            }
            try await publishIdentity(mine.identity ?? "{}", device: mine.deviceId, code: code)
            _ = try await relay.call("POST", "/keypackages", body: try c.keyPackagesBody(count: Self.keyPackages), device: mine.deviceId)
            mine.published = true
            mine.identity = nil
            try putJ(ChatNS.state, "me", mine)
            try flushed()
        }
        me = mine
        if mine.staleCleaned != true { await cleanupStaleDevices() }
        cursorValue = getJ(String.self, ChatNS.state, "cursor") ?? ""
        saveHint()
    }

    /// `chat-identity-set` (hearthd 0.144.0): a NEW key over an existing one needs a second-factor code on an account
    /// that has one (403 `needs: code`: the same body again with `code`), and is limited to once an hour on one
    /// without (429). The code goes into this one request only; it is never kept.
    private func publishIdentity(_ body: String, device: String, code: String?) async throws {
        var send = body
        if let code {
            var o = RelayJSON.object(body)
            o["code"] = code
            send = RelayJSON.string(o)
        }
        do {
            _ = try await relay.call("PUT", "/identity", body: send, device: device)
        } catch let e as APIError where e.status == 403 && RelayWords.needsCode(e) {
            throw IdentityCodeNeeded(reason: RelayWords.codeReason(e), message: e.message)
        } catch let e as APIError where e.status == 429 {
            throw ChatProblem(RelayWords.identityReplaceLimited(e))
        }
    }

    /// The identity waiting for a second-factor code, sent again with it.
    func publishIdentity(code: String) async throws {
        try await op {
            try await register(label: me?.label ?? deviceLabel, code: code.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        onChange?([], 0)
    }

    // MARK: the lock

    func unlock(_ passcode: Passcode) async throws {
        try await op {
            let s = try theStore()
            do { try s.unlock(passcode: passcode) } catch ChatError.Wiped { wipedHere(); throw ChatError.Wiped }
            try await afterUnlock()
        }
    }

    /// Within the unlock window and the same boot: no passcode (never after a restart, never after Lock now).
    func resume() async throws {
        try await op {
            try theStore().resume()
            try await afterUnlock()
        }
    }

    private func afterUnlock() async throws {
        let s = try theStore()
        client = try s.loadClient()
        me = getJ(ChatMe.self, ChatNS.state, "me")
        if me == nil || me?.published != true || client == nil {
            try await register(label: me?.label ?? deviceLabel)
        }
        cursorValue = getJ(String.self, ChatNS.state, "cursor") ?? ""
        saveHint()
        // a cleanup that failed at setup is tried again at each start until it is done
        if me?.staleCleaned != true { await cleanupStaleDevices() }
        Task { try? await self.refillKeyPackages() }
    }

    /// Setting chat up again (hearth-chat-core 0.1.1): the account's devices the new signed list does not name are
    /// removed from the relay (`chat-devices` as it comes -> `staleOwnDevices` -> `chat-device-remove` each). Until
    /// then other apps skip them; a failure leaves the mark unset, so the next start tries again.
    private func cleanupStaleDevices() async {
        guard let c = client, var m = me else { return }
        do {
            _ = try await StaleCleanup.run(relay: relay, device: m.deviceId) { answer in try c.staleOwnDevices(devicesJson: answer) }
            m.staleCleaned = true
            me = m
            try putJ(ChatNS.state, "me", m)
            try flushed()
        } catch {
            // offline or refused: the next start tries again
        }
    }

    /// Key packages under 20: 30 more (each conversation started with this phone takes one).
    func refillKeyPackages() async throws {
        try await op {
            guard let c = client, let d = me?.deviceId else { return }
            let n = (RelayJSON.object(try await relay.call("GET", "/keypackages", device: d))["count"] as? Int) ?? 0
            if n < Self.refillBelow {
                _ = try await relay.call("POST", "/keypackages", body: try c.keyPackagesBody(count: Self.keyPackages), device: d)
                try flushed()
            }
        }
    }

    /// The app left the foreground: the keys in memory overwritten; a daily/weekly unlock stays cached for `resume`.
    func lock() async {
        _ = try? await op {
            if let c = client { try? store?.saveClient(client: c) }
            client = nil
            try? store?.lock()
        }
    }

    /// Lock now: the cached unlock goes too (the next open asks whatever the window).
    func lockHard() async {
        _ = try? await op {
            if let c = client { try? store?.saveClient(client: c) }
            client = nil
            try? store?.lockHard()
        }
    }

    /// The store erased itself (wipe after N wrong passcodes): the Keychain items go, and the device leaves the account
    /// (a pending removal, tried until the realm answers).
    private func wipedHere() {
        let hint = ChatHintStore.load(account: account)
        client = nil; me = nil; store = nil
        Self.eraseKeychain(account)
        ChatHintStore.remove(account: account)
        if let d = hint?.device { PendingRemovalStore.add(PendingRemoval(account: account, realm: realm, device: d)) }
    }

    /// The pending removals of this account, tried now (answers how many are left).
    @discardableResult
    func retryPendingRemovals() async -> Int {
        let mine = PendingRemovalStore.load().filter { $0.account == account }
        guard !mine.isEmpty else { return 0 }
        let r = relay
        let left = await PendingRemovals.retry(mine) { _ in r }
        PendingRemovalStore.replace { all in all.filter { $0.account != account } + left }
        return left.count
    }

    var pendingRemovals: Int { PendingRemovalStore.load().filter { $0.account == account }.count }

    // MARK: delivery

    private struct SyncAdapter: ChatSyncCore {
        let e: ChatEngine
        func cursor() async -> String { e.cursorValue }
        func ingest(_ pageJSON: String) async throws -> IngestOutcome {
            guard let c = e.client else { throw ChatError.Locked }
            let r = try c.ingest(pageJson: pageJSON)
            e.pending += r.events
            e.pendingErrors += r.errors
            return IngestOutcome(listsNeeded: r.listsNeeded)
        }
        func trust(_ address: String, answer: String?) async throws { try e.takeTrust(address, answer) }
        func commit(cursor: String) async throws { try await e.applyPending(cursor: cursor) }
        func afterAck() async throws { try await e.afterAck() }
    }

    private var sync: ChatSync? {
        guard let d = me?.deviceId, client != nil else { return nil }
        return ChatSync(relay: relay, device: d, core: SyncAdapter(e: self))
    }

    /// Everything after the cursor (`chat-changes`), taken in, written, acked.
    func catchUp() async throws {
        try await op { try await syncLocked() }
    }

    private func syncLocked() async throws {
        guard let s = sync else { throw ChatError.Locked }
        try await s.run()
    }

    /// One long poll: held outside the gate (25 s must not stop a send), taken in under it.
    func longPollOnce() async throws {
        guard let d = me?.deviceId, client != nil else { throw ChatError.Locked }
        let since = cursorValue
        let page = try await relay.call("GET", "/wait", query: [URLQueryItem(name: "since", value: since), URLQueryItem(name: "timeout", value: demo ? "2" : "25")], body: nil, device: d, timeout: 60)
        try await op {
            guard let s = sync else { throw ChatError.Locked }
            let (_, more) = try await s.take(page)
            if more { try await s.run() }
        }
    }

    /// A WebSocket `items` frame.
    func ingestFrame(_ text: String) async throws {
        try await op {
            guard let s = sync else { throw ChatError.Locked }
            let (_, more) = try await s.take(text)
            if more { try await s.run() }
        }
    }

    private func takeTrust(_ address: String, _ answer: String?) throws {
        guard let c = client, let answer else { return }
        let key = RelayJSON.object(answer)["identity_key"] as? String ?? ""
        do {
            _ = try c.trustIdentity(address: address, answerJson: answer)
            let seen = getJ(IdentSeen.self, ChatNS.ident, address)
            if seen == nil || seen?.key != key { try putJ(ChatNS.ident, address, IdentSeen(key: key, changed: false)) }
        } catch ChatError.IdentityChanged {
            try putJ(ChatNS.ident, address, IdentSeen(key: key, changed: true))
        } catch {
            var s = getJ(IdentSeen.self, ChatNS.ident, address) ?? IdentSeen(key: key, changed: false)
            s.problem = (error as? LocalizedError)?.errorDescription ?? "refused"
            try putJ(ChatNS.ident, address, s)
        }
    }

    private func fetchTrust(_ address: String) async throws {
        let answer: String?
        do { answer = try await relay.call("GET", "/identity/" + RelayJSON.pathComponent(address), device: me?.deviceId) }
        catch let e as APIError where e.status == 404 { answer = nil }
        try takeTrust(address, answer)
    }

    private func meta(_ gid: String) -> ConvMeta { getJ(ConvMeta.self, ChatNS.conv, gid) ?? ConvMeta(gid: gid, now: now) }

    private func people(_ gid: String) -> [String] {
        guard let convs = try? client?.conversations(), let g = convs.first(where: { $0.groupId == gid }) else { return [] }
        var seen = Set<String>()
        return g.members.map(\.address).filter { seen.insert($0).inserted }
    }

    private func addSystem(_ gid: String, _ text: String, ts: Double? = nil) throws {
        let m = StoredMessage.system(text, ts: ts ?? now)
        try putJ(ChatNS.messages(gid), ChatRecords.messageKey(ts: m.ts, id: m.id), m)
    }

    /// The events of the pages taken in, as the device's records; the cursor kept; the store written (before the ack).
    private func applyPending(cursor: String) async throws {
        let events = pending, errors = pendingErrors
        pending = []; pendingErrors = []
        var metas: [String: ConvMeta] = [:]
        var touched = Set<String>()
        var arrived = 0
        func M(_ gid: String) -> ConvMeta { touched.insert(gid); return metas[gid] ?? meta(gid) }
        for e in events {
            switch e {
            case let .joined(gid, _, members, inviter, request, _, replaced):
                if let r = replaced, r.needsConfirmation {
                    // NOTHING changed yet: another copy of a conversation this device has, kept aside until the person
                    // chooses (pendingReplacements, saved with the client)
                    var m = M(gid)
                    let offered = Self.addresses(members), mine = Self.addresses(r.previousMembers)
                    try addSystem(gid, "\(inviter ?? "Someone") offers another copy of this conversation, with \(offered.joined(separator: ", ")); yours is with \(mine.joined(separator: ", ")).")
                    metas[gid] = m
                    continue
                }
                if let r = replaced, !r.needsConfirmation {
                    var m = M(gid)
                    m.active = true; m.lastTs = now
                    try addSystem(gid, "You were added back to this conversation.")
                    metas[gid] = m
                    continue
                }
                var m = M(gid)
                m.request = request; m.inviter = inviter; m.lastTs = now; m.active = true
                if let inviter, inviter != address { try addSystem(gid, "\(inviter) started this conversation with you."); arrived += 1 }
                else { try addSystem(gid, "You joined.") }
                metas[gid] = m
            case let .message(gid, _, sender, id, ts, kind, text, to, emoji, name):
                var m = M(gid)
                let from = sender.address
                let mine = from == address
                let t = ts > 0 ? Double(ts) : now
                switch kind {
                case "text", "reply":
                    let key = ChatRecords.messageKey(ts: t, id: id)
                    try putJ(ChatNS.messages(gid), key, StoredMessage(id: id, ts: t, from: from, kind: kind, text: text, to: to, state: .received))
                    try putJ(ChatNS.mid, id, MessageWhere(gid: gid, key: key))
                    if let text { try store?.index(doc: id, text: text) }
                    m.lastTs = max(m.lastTs, t)
                    m.preview = String((text ?? "").prefix(120))
                    m.previewFrom = from
                    if !mine { if viewing != gid { m.unread += 1 }; arrived += 1 }
                case "reaction":
                    let k = "\(to ?? "")|\(from)"
                    if let emoji, !emoji.isEmpty { try putJ(ChatNS.reactions(gid), k, StoredReaction(emoji: emoji, from: from, to: to ?? "", ts: t)) }
                    else { del(ChatNS.reactions(gid), k) }
                case "group-meta":
                    m.name = name ?? ""
                    try addSystem(gid, (name ?? "").isEmpty ? "\(from) removed the conversation's name." : "\(from) named the conversation \u{201C}\(name ?? "")\u{201D}.", ts: t)
                case "edit", "delete":
                    if let to, let w = getJ(MessageWhere.self, ChatNS.mid, to), var rec = getJ(StoredMessage.self, ChatNS.messages(gid), w.key), rec.from == from {
                        if kind == "edit" { rec.text = text; rec.edited = true; try store?.index(doc: rec.id, text: text ?? "") }
                        else { rec.text = nil; rec.deleted = true }
                        try putJ(ChatNS.messages(gid), w.key, rec)
                    }
                default:
                    try addSystem(gid, "Someone sent something this version of the app cannot show yet.", ts: t)
                }
                metas[gid] = m
            case let .commit(gid, _, _, added, removed, removedMe, problems):
                var m = M(gid)
                let before = Set(m.people)
                let nowPeople = Set(people(gid))
                var seenA = Set<String>()
                for a in added.map(\.address) where seenA.insert(a).inserted {
                    try addSystem(gid, before.contains(a) ? "\(a) added a device." : "\(a) joined.")
                }
                var seenR = Set<String>()
                for a in removed.map(\.address) where seenR.insert(a).inserted {
                    if a == address && removedMe { continue }
                    try addSystem(gid, nowPeople.contains(a) ? "\(a) removed a device." : "\(a) left the conversation.")
                }
                if removedMe { m.active = false; try addSystem(gid, "You are no longer in this conversation.") }
                for p in problems { try addSystem(gid, "Warning: a change was refused: \(p)") }
                metas[gid] = m
            case let .proposal(gid, _, _, _):
                commitFor.insert(gid)
            case .ignored:
                break
            }
        }
        for err in errors where err.error.range(of: #"not.*member|unlisted|ghost|forged"#, options: [.regularExpression, .caseInsensitive]) != nil {
            try addSystem(err.groupId, "Warning: \(err.error)")
        }
        for (gid, var m) in metas {
            m.people = people(gid)
            for a in m.people where getJ(IdentSeen.self, ChatNS.ident, a) == nil { try? await fetchTrust(a) }
            if let probs = try? client?.checkGroup(groupId: gid) {
                let sig = probs.joined(separator: "|")
                if !probs.isEmpty && sig != m.problems { for p in probs { try addSystem(gid, "Warning: \(p)") } }
                m.problems = sig
            }
            try putJ(ChatNS.conv, gid, m)
        }
        cursorValue = cursor
        try putJ(ChatNS.state, "cursor", cursor)
        try flushed()
        saveHint()
        if !touched.isEmpty || arrived > 0 { onChange?(touched, arrived) }
    }

    private func afterAck() async throws {
        let gids = commitFor
        commitFor = []
        for gid in gids { await commitPending(gid) }
    }

    /// A member's leave waits for a commit: whichever member sees it first makes it (a 409: another did).
    private func commitPending(_ gid: String) async {
        guard let c = client, let d = me?.deviceId, let body = try? c.commitPending(groupId: gid) else { return }
        do {
            _ = try await relay.call("POST", "/conversations/\(gid)/commits", body: body, device: d)
            try c.commitAccepted(groupId: gid)
        } catch {
            try? c.commitRefused(groupId: gid)
        }
        try? flushed()
        onChange?([gid], 0)
    }

    /// Post a commit made by `make`; a 409 (the conversation moved on) fetches, applies and makes it again.
    private func postCommit(_ gid: String, _ make: () throws -> String) async throws {
        guard let c = client, let d = me?.deviceId else { throw ChatError.Locked }
        for _ in 0..<4 {
            let body = try make()
            try flushed()
            do {
                _ = try await relay.call("POST", "/conversations/\(gid)/commits", body: body, device: d)
                try c.commitAccepted(groupId: gid)
                try flushed()
                return
            } catch let e as APIError where e.status == 409 {
                try? c.commitRefused(groupId: gid)
                try flushed()
                try await syncLocked()
            } catch {
                try? c.commitRefused(groupId: gid)
                try flushed()
                throw error
            }
        }
        throw ChatProblem("The conversation kept changing; try again in a moment.")
    }

    /// The hint the locked background check reads (device and cursor only).
    private func saveHint() {
        guard let d = me?.deviceId else { return }
        var h = ChatHintStore.load(account: account) ?? LockedCheck.Hint(device: d, cursor: cursorValue)
        h.device = d; h.cursor = cursorValue
        if let n = RelayJSON.seq(cursorValue), n > h.notifiedSeq { h.notifiedSeq = n }
        ChatHintStore.save(h, account: account)
    }

    // MARK: what the screens show

    func conversations() async -> [ConvRow] {
        (try? await op { rows() }) ?? []
    }

    private func rows() -> [ConvRow] {
        guard let convs = try? client?.conversations() else { return [] }
        var offers: [String: ReplaceOffer] = [:]
        for p in (try? client?.pendingReplacements()) ?? [] {
            let prev = convs.first { $0.groupId == p.groupId }.map { Self.addresses($0.members) } ?? []
            offers[p.groupId] = ReplaceOffer(inviter: p.inviter?.address ?? "Someone", offered: Self.addresses(p.members), previous: prev)
        }
        return convs.map { g in
            let m = meta(g.groupId)
            var seen = Set<String>()
            let people = g.members.map(\.address).filter { seen.insert($0).inserted }
            let others = people.filter { $0 != address }
            let name = g.name.isEmpty ? m.name : g.name
            return ConvRow(gid: g.groupId, title: ChatRecords.title(name: name, people: people, me: address), named: !name.isEmpty,
                           request: g.request, active: g.active, people: people, others: others, unread: m.unread,
                           lastTs: m.lastTs, preview: m.preview, previewMine: m.previewFrom == address,
                           group: others.count > 1 || !name.isEmpty,
                           changed: others.contains { getJ(IdentSeen.self, ChatNS.ident, $0)?.changed == true },
                           inviter: m.inviter,
                           staleAccounts: Self.addresses(g.staleDevices),
                           staleVersions: Dictionary(Self.addresses(g.staleDevices).map { ($0, (try? client?.trustInfo(address: $0))?.version ?? 0) }, uniquingKeysWith: { a, _ in a }),
                           offer: offers[g.groupId])
        }.sorted { $0.lastTs > $1.lastTs }
    }

    func thread(_ gid: String, limit: Int = 400) async -> ThreadSnapshot? {
        try? await op {
            guard let conv = rows().first(where: { $0.gid == gid }) else { return nil }
            let keys = keysOf(ChatNS.messages(gid)).sorted().suffix(limit)
            var reacts: [String: [String: [String]]] = [:]
            for k in keysOf(ChatNS.reactions(gid)) {
                guard let r = getJ(StoredReaction.self, ChatNS.reactions(gid), k) else { continue }
                reacts[r.to, default: [:]][r.emoji, default: []].append(r.from)
            }
            let lines: [ThreadLine] = keys.compactMap { k in
                guard let m = getJ(StoredMessage.self, ChatNS.messages(gid), k) else { return nil }
                var quote: ThreadLine.Quote?
                if let to = m.to {
                    if let w = getJ(MessageWhere.self, ChatNS.mid, to), let q = getJ(StoredMessage.self, ChatNS.messages(w.gid), w.key) {
                        quote = .init(from: q.from ?? "", text: q.deleted ? "deleted" : (q.text ?? ""))
                    } else { quote = .init(from: "", text: "an earlier message") }
                }
                let rs = (reacts[m.id] ?? [:]).map { ThreadLine.Reaction(emoji: $0.key, people: $0.value, mine: $0.value.contains(address)) }.sorted { $0.emoji < $1.emoji }
                return ThreadLine(id: m.id, ts: m.ts, from: m.from, mine: m.from == address, kind: m.kind, text: m.text,
                                  deleted: m.deleted, edited: m.edited, state: m.state, error: m.error, quote: quote, reactions: rs)
            }
            var verified: [String: Bool] = [:], changed: [String: Bool] = [:]
            for a in conv.others {
                verified[a] = (try? client?.isVerified(address: a)) ?? false
                changed[a] = getJ(IdentSeen.self, ChatNS.ident, a)?.changed ?? false
            }
            return ThreadSnapshot(conv: conv, lines: lines, verified: verified, changed: changed)
        } ?? nil
    }

    /// The conversation on screen (its unread count goes to 0; arrivals there do not count).
    func view(_ gid: String?) async {
        _ = try? await op {
            viewing = gid
            guard let gid else { return }
            var m = meta(gid)
            if m.unread > 0 { m.unread = 0; try putJ(ChatNS.conv, gid, m); try flushed() }
        }
    }

    func unreadTotal() async -> Int {
        (try? await op { keysOf(ChatNS.conv).reduce(0) { $0 + (getJ(ConvMeta.self, ChatNS.conv, $1)?.unread ?? 0) } }) ?? 0
    }

    func search(_ q: String) async -> [ChatSearchHit] {
        let t = q.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return [] }
        return (try? await op {
            let ids = (try? store?.search(query: t)) ?? []
            return ids.prefix(50).compactMap { id -> ChatSearchHit? in
                guard let w = getJ(MessageWhere.self, ChatNS.mid, id), let m = getJ(StoredMessage.self, ChatNS.messages(w.gid), w.key), !m.deleted else { return nil }
                return ChatSearchHit(id: id, gid: w.gid, ts: m.ts, from: m.from, text: m.text ?? "")
            }.sorted { $0.ts > $1.ts }
        }) ?? []
    }

    // MARK: sending

    func send(_ gid: String, _ text: String, replyTo: String?) async throws {
        let t = text
        guard !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ChatProblem("Nothing to send.") }
        try await op {
            guard let c = client else { throw ChatError.Locked }
            let out = try c.sendText(groupId: gid, text: t, replyTo: replyTo)
            let ts = now
            let key = ChatRecords.messageKey(ts: ts, id: out.messageId)
            var rec = StoredMessage(id: out.messageId, ts: ts, from: address, kind: replyTo == nil ? "text" : "reply", text: t, to: replyTo, state: .sending)
            rec.out = out.bodyJson
            try putJ(ChatNS.messages(gid), key, rec)
            try putJ(ChatNS.mid, out.messageId, MessageWhere(gid: gid, key: key))
            try store?.index(doc: out.messageId, text: t)
            var m = meta(gid)
            m.lastTs = ts; m.preview = String(t.prefix(120)); m.previewFrom = address
            if m.request { m.request = false; try? c.accept(groupId: gid) }
            try putJ(ChatNS.conv, gid, m)
            try flushed()                    // the ratchet moved: written before anything leaves
            onChange?([gid], 0)
            try await post(gid, key, &rec)
        }
        onChange?([gid], 0)
    }

    private func post(_ gid: String, _ key: String, _ rec: inout StoredMessage) async throws {
        guard let d = me?.deviceId, let c = client else { throw ChatError.Locked }
        for attempt in 0..<3 {
            do {
                _ = try await relay.call("POST", "/conversations/\(gid)/messages", body: rec.out, device: d)
                rec.state = .sent; rec.out = nil; rec.error = nil
                try putJ(ChatNS.messages(gid), key, rec)
                try flushed()
                return
            } catch let e as APIError where e.status == 409 && attempt < 2 {
                // made at an epoch the relay no longer takes: catch up, encrypt again
                try await syncLocked()
                rec.out = try c.sendText(groupId: gid, text: rec.text ?? "", replyTo: rec.to).bodyJson
                try putJ(ChatNS.messages(gid), key, rec)
                try flushed()
            } catch {
                rec.state = .failed
                rec.error = userMessage(error)
                try putJ(ChatNS.messages(gid), key, rec)
                try flushed()
                return
            }
        }
    }

    func retry(_ gid: String, _ id: String) async throws {
        try await op {
            guard let w = getJ(MessageWhere.self, ChatNS.mid, id), var rec = getJ(StoredMessage.self, ChatNS.messages(gid), w.key), rec.state == .failed else { return }
            rec.state = .sending
            try await post(gid, w.key, &rec)
        }
        onChange?([gid], 0)
    }

    func react(_ gid: String, to: String, emoji: String) async throws {
        try await op {
            guard let c = client, let d = me?.deviceId else { throw ChatError.Locked }
            let k = "\(to)|\(address)"
            let cur = getJ(StoredReaction.self, ChatNS.reactions(gid), k)
            let next = cur?.emoji == emoji ? "" : emoji
            let out = try c.react(groupId: gid, to: to, emoji: next)
            if next.isEmpty { del(ChatNS.reactions(gid), k) } else { try putJ(ChatNS.reactions(gid), k, StoredReaction(emoji: next, from: address, to: to, ts: now)) }
            try flushed()
            _ = try await relay.call("POST", "/conversations/\(gid)/messages", body: out.bodyJson, device: d)
        }
        onChange?([gid], 0)
    }

    func rename(_ gid: String, _ name: String) async throws {
        try await op { try await renameLocked(gid, name) }
        onChange?([gid], 0)
    }

    private func renameLocked(_ gid: String, _ raw: String) async throws {
        guard let c = client, let d = me?.deviceId else { throw ChatError.Locked }
        let name = String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(100))
        let out = try c.rename(groupId: gid, name: name)
        var m = meta(gid); m.name = name; try putJ(ChatNS.conv, gid, m)
        try addSystem(gid, name.isEmpty ? "You removed the conversation's name." : "You named the conversation \u{201C}\(name)\u{201D}.")
        try flushed()
        _ = try await relay.call("POST", "/conversations/\(gid)/messages", body: out.bodyJson, device: d)
    }

    // MARK: starting conversations, members

    func lookup(_ a: String) async throws -> ChatLookup {
        ChatLookup(json: try await relay.call("GET", "/lookup", query: [URLQueryItem(name: "address", value: ChatRecords.normalize(a))]))
    }

    private func claim(_ addresses: [String]) async throws -> (String, [String]) {
        let ans = try await relay.call("POST", "/keypackages/claim", body: RelayJSON.string(["addresses": addresses]), device: me?.deviceId)
        let o = RelayJSON.object(ans)
        var missing = ((o["missing"] as? [String]) ?? []) + ((o["refused"] as? [String]) ?? [])
        missing = Array(Set(missing.filter { $0 != address })).sorted()
        return (ans, missing)
    }

    /// A conversation with `addresses` (one: a chat with them; more: a group), named `name` when given.
    func newConversation(_ addresses: [String], name: String) async throws -> String {
        let gid: String = try await op {
            guard let c = client, let d = me?.deviceId else { throw ChatError.Locked }
            guard !addresses.isEmpty else { throw ChatProblem("Type the address of the person to chat with.") }
            if addresses.count + 1 > ChatRecords.maxPeople { throw ChatProblem("A conversation holds \(ChatRecords.maxPeople) people at most.") }
            var no: [String] = []
            for a in addresses { if !(try await lookup(a)).reachable { no.append(a) } }
            if !no.isEmpty { throw ChatProblem(ChatRecords.unreachable(no)) }
            for a in addresses + [address] { try await fetchTrust(a) }
            if let a = addresses.first(where: { getJ(IdentSeen.self, ChatNS.ident, $0)?.changed == true }) {
                throw ChatProblem(String(localized: "\(a)\u{2019}s safety number changed: accept the new safety number first (their safety number, in the conversation\u{2019}s people)."))
            }
            let (claimJSON, missing) = try await claim(addresses + [address])
            if !missing.isEmpty { throw ChatProblem(ChatRecords.unreachable(missing)) }
            let created = try c.createConversation(claimJson: claimJSON)
            let leftOut = StaleWords.addresses(of: created.skippedDevices, claim: claimJSON)
            try flushed()
            do {
                _ = try await relay.call("POST", "/conversations", body: created.bodyJson, device: d)
            } catch {
                try? c.forget(groupId: created.groupId)
                try flushed()
                throw error
            }
            var m = meta(created.groupId)
            m.people = people(created.groupId); m.active = true; m.request = false
            try putJ(ChatNS.conv, created.groupId, m)
            try addSystem(created.groupId, addresses.count > 1 ? "You started a group with \(addresses.joined(separator: ", "))." : "You started a conversation with \(addresses[0]).")
            for a in leftOut { try addSystem(created.groupId, StaleWords.leftOut(a)) }
            try flushed()
            if !name.trimmingCharacters(in: .whitespaces).isEmpty { try await renameLocked(created.groupId, name) }
            return created.groupId
        }
        onChange?([gid], 0)
        return gid
    }

    func add(_ gid: String, _ list: [String]) async throws {
        try await op {
            guard let c = client else { throw ChatError.Locked }
            let have = people(gid)
            let addresses = list.filter { !have.contains($0) }
            if addresses.isEmpty { throw ChatProblem("They are in the conversation already.") }
            if have.count + addresses.count > ChatRecords.maxPeople { throw ChatProblem("A conversation holds \(ChatRecords.maxPeople) people at most.") }
            var no: [String] = []
            for a in addresses { if !(try await lookup(a)).reachable { no.append(a) } }
            if !no.isEmpty { throw ChatProblem(ChatRecords.unreachable(no)) }
            for a in addresses { try await fetchTrust(a) }
            if let a = addresses.first(where: { getJ(IdentSeen.self, ChatNS.ident, $0)?.changed == true }) {
                throw ChatProblem(String(localized: "\(a)\u{2019}s safety number changed: accept the new safety number first."))
            }
            try await syncLocked()
            let (claimJSON, missing) = try await claim(addresses)
            if !missing.isEmpty { throw ChatProblem(ChatRecords.unreachable(missing)) }
            var body = ""
            try await postCommit(gid) { body = try c.add(groupId: gid, claimJson: claimJSON); return body }
            for a in StaleWords.addresses(of: StaleWords.skipped(inCommitBody: body), claim: claimJSON) { try addSystem(gid, StaleWords.leftOut(a)) }
            var m = meta(gid)
            let before = m.people
            m.people = people(gid)
            try putJ(ChatNS.conv, gid, m)
            for a in addresses where !before.contains(a) { try addSystem(gid, "You added \(a).") }
            try flushed()
        }
        onChange?([gid], 0)
    }

    func remove(_ gid: String, _ who: String) async throws {
        try await op {
            guard let c = client else { throw ChatError.Locked }
            let a = ChatRecords.normalize(who)
            try await syncLocked()
            try await postCommit(gid) { try c.removeAccount(groupId: gid, address: a) }
            var m = meta(gid); m.people = people(gid); try putJ(ChatNS.conv, gid, m)
            try addSystem(gid, "You removed \(a).")
            try flushed()
        }
        onChange?([gid], 0)
    }

    func leave(_ gid: String) async throws {
        try await op {
            guard let c = client, let d = me?.deviceId else { throw ChatError.Locked }
            try await syncLocked()
            let props = try c.leave(groupId: gid)
            try flushed()
            for p in props { _ = try await relay.call("POST", "/conversations/\(gid)/proposals", body: p, device: d) }
            var m = meta(gid); m.leaving = true; try putJ(ChatNS.conv, gid, m)
            try addSystem(gid, "You left. The others\u{2019} apps take you out when they next connect.")
            try flushed()
        }
        onChange?([gid], 0)
    }

    /// Take the old devices (of people who set chat up again) out of the conversation: `removeStale`'s commit,
    /// posted like any commit.
    func removeStale(_ gid: String) async throws {
        try await op {
            guard let c = client else { throw ChatError.Locked }
            try await syncLocked()
            let who = rows().first { $0.gid == gid }?.staleAccounts ?? []
            // 0.1.2: the core removes only after each stale account's list was taken in within two minutes (a relay
            // withholding a newer list must not make this phone remove someone's new device): fetched now, on the
            // person's press, never by a timer
            for a in who { try await fetchTrust(a) }
            try await postCommit(gid) {
                guard let b = try c.removeStale(groupId: gid) else { throw ChatProblem(String(localized: "There are no old devices in this conversation.")) }
                return b
            }
            try addSystem(gid, who.isEmpty ? "You took the old devices out." : "You took the old devices of \(who.joined(separator: ", ")) out.")
            try flushed()
        }
        onChange?([gid], 0)
    }

    /// The people's signed device lists asked again (a conversation's people opened): a changed safety number or an
    /// old device shows.
    func refreshTrust(_ gid: String) async {
        _ = try? await op {
            for a in people(gid) where a != address { try? await fetchTrust(a) }
            try flushed()
        }
        onChange?([gid], 0)
    }

    static func addresses(_ ms: [ChatMember]) -> [String] {
        var seen = Set<String>()
        return ms.map(\.address).filter { seen.insert($0).inserted }
    }

    /// The person chose the offered copy of a conversation (`confirmReplace`): this device switches to it.
    func confirmReplace(_ gid: String) async throws {
        try await op {
            guard let c = client else { throw ChatError.Locked }
            let e = try c.confirmReplace(groupId: gid)
            pending.append(e)
            try await applyPending(cursor: cursorValue)
            try addSystem(gid, "You switched to the offered copy of this conversation.")
            try flushed()
        }
        onChange?([gid], 0)
    }

    /// The person kept their own copy (`declineReplace`).
    func declineReplace(_ gid: String) async throws {
        try await op {
            guard let c = client else { throw ChatError.Locked }
            try c.declineReplace(groupId: gid)
            try addSystem(gid, "You kept your copy of this conversation.")
            try flushed()
        }
        onChange?([gid], 0)
    }

    enum Answer: String { case accept, decline, block }

    func answer(_ gid: String, _ a: Answer) async throws {
        try await op {
            guard let c = client else { throw ChatError.Locked }
            do { _ = try await relay.call("POST", "/requests/\(gid)/\(a.rawValue)") }
            catch let e as APIError where e.status == 404 || e.status == 405 { /* the choice still holds here */ }
            if a == .accept {
                try c.accept(groupId: gid)
                var m = meta(gid); m.request = false; try putJ(ChatNS.conv, gid, m)
            } else {
                forgetConversation(gid)
            }
            try flushed()
        }
        onChange?([gid], 0)
    }

    private func forgetConversation(_ gid: String) {
        try? client?.forget(groupId: gid)
        for ns in [ChatNS.messages(gid), ChatNS.reactions(gid)] { for k in keysOf(ns) { del(ns, k) } }
        del(ChatNS.conv, gid)
    }

    func removeConversation(_ gid: String) async {
        _ = try? await op { forgetConversation(gid); try flushed() }
        onChange?([gid], 0)
    }

    // MARK: verifying people

    func safety(_ who: String) async throws -> SafetyFacts {
        try await op {
            guard let c = client else { throw ChatError.Locked }
            let a = ChatRecords.normalize(who)
            if getJ(IdentSeen.self, ChatNS.ident, a) == nil { try? await fetchTrust(a) }
            let n = try c.safetyNumber(address: a)
            let info = try c.trustInfo(address: a)
            return SafetyFacts(address: a, number: n, groups: ChatRecords.safetyGroups(n), qr: ChatRecords.safetyQR(n),
                               verified: try c.isVerified(address: a), changed: getJ(IdentSeen.self, ChatNS.ident, a)?.changed ?? info.keyChanged,
                               devices: info.devices.map { $0.label.isEmpty ? $0.kind : "\($0.label) (\($0.kind))" })
        }
    }

    func setVerified(_ who: String, _ yes: Bool) async throws {
        try await op {
            guard let c = client else { throw ChatError.Locked }
            let a = ChatRecords.normalize(who)
            let ident = getJ(IdentSeen.self, ChatNS.ident, a)
            if yes && (ident == nil || ident?.changed == true) { throw ChatProblem("Accept the new safety number first.") }
            try c.setVerified(address: a, verified: yes)
            try flushed()
        }
        onChange?([], 0)
    }

    func acceptIdentityChange(_ who: String) async throws {
        try await op {
            guard let c = client else { throw ChatError.Locked }
            let a = ChatRecords.normalize(who)
            let ans = try await relay.call("GET", "/identity/" + RelayJSON.pathComponent(a), device: me?.deviceId)
            try c.acceptIdentityChange(address: a, answerJson: ans)
            try putJ(ChatNS.ident, a, IdentSeen(key: RelayJSON.object(ans)["identity_key"] as? String ?? "", changed: false))
            try flushed()
            try await syncLocked()
        }
        onChange?([], 0)
    }

    // MARK: settings

    func settings() async throws -> ChatSettings { ChatSettings(json: try await relay.call("GET", "/settings")) }

    func setSettings(who: ChatSettings.Who?, requests: Bool?) async throws -> ChatSettings {
        let cur = try await settings()
        return ChatSettings(json: try await relay.call("PUT", "/settings", body: cur.body(who: who, requests: requests)))
    }

    func devices() async throws -> [ChatDeviceRow] {
        ChatDeviceRow.list(try await relay.call("GET", "/devices", device: me?.deviceId), me: me?.deviceId)
    }

    func removeDevice(_ id: String) async throws {
        _ = try await relay.call("DELETE", "/devices/\(id)")
    }

    func setLock(window: UnlockWindow, wipeAfter: UInt32) async throws {
        try await op { try theStore().setPolicy(window: window, wipeAfter: wipeAfter); ChatFiles.protect(account: account) }
    }

    func changePasscode(old: Passcode, new: Passcode) async throws {
        try await op {
            do { try theStore().changePasscode(old: old, new: new) } catch ChatError.Wiped { wipedHere(); throw ChatError.Wiped }
            ChatFiles.protect(account: account)
        }
    }

    /// Forget chat on this phone: every record here goes, the Keychain secret and the enclave key with them, and the
    /// device leaves the account -- at once when the realm answers, else as a pending removal tried at each start and
    /// when the network comes back. Answers whether the realm took it now.
    @discardableResult
    func forget() async -> Bool {
        var removedNow = true
        _ = try? await op {
            let d = me?.deviceId ?? ChatHintStore.load(account: account)?.device
            if let d {
                do {
                    _ = try await relay.call("DELETE", "/devices/\(d)")
                } catch let e as APIError where e.status == 404 || e.status == 410 || ResetRule.signal(for: e) != nil {
                    // the realm does not know it (any more), or was reset
                } catch {
                    removedNow = false
                    PendingRemovalStore.add(PendingRemoval(account: account, realm: realm, device: d))
                }
            }
            client = nil; me = nil; cursorValue = ""
            if let s = store { try? s.erase() } else if let s = try? theStore() { try? s.erase() }
            store = nil
            try? FileManager.default.removeItem(atPath: (try? ChatFiles.storePath(account: account)) ?? "")
            Self.eraseKeychain(account)
            ChatHintStore.remove(account: account)
        }
        onChange?([], 0)
        return removedNow
    }

    /// Whether the store on this phone exists (without opening it).
    func storeExists() async -> Bool {
        (try? await op { try theStore().exists() }) ?? false
    }

    /// Whether this phone has a chat store from before the strict setup (no recorded epoch): erased, never opened.
    func isOldAlphaStore() async -> Bool {
        ResetRule.isOldAlphaStore(storeExists: await storeExists(), recorded: ChatEpochStore.load(account: account))
    }

    /// Asks the relay whether it has reset chat since this phone was set up: its epoch is above the recorded one, or it
    /// says 409 `chat_reset_required`, or it has no chat identity for this account while this phone (which published
    /// one) thinks it is set up. Errors that say nothing (offline, a 5xx) are no reason to erase anything.
    func relayHasReset() async -> Bool {
        guard let recorded = ChatEpochStore.load(account: account) else { return false }
        do {
            let a = try await relay.call("GET", "/devices")
            if let e = ResetRule.epoch(inAnswer: a), ResetRule.mustReset(recorded: recorded, .epoch(e)) { return true }
        } catch {
            if let s = ResetRule.signal(for: error), ResetRule.mustReset(recorded: recorded, s) { return true }
        }
        // only a phone that published its identity can tell that the relay lost it
        if ChatHintStore.load(account: account) != nil, case .none = await identityCheck() { return true }
        return false
    }

    /// The reset (copy deck 9.5): the core erases the store file (`wipeLocalChatStore`), and the phone's own secret goes
    /// too -- the Keychain items the core cannot reach: the device secret and its enclave key, the unlock's session
    /// secret, the rollback floor, the hint, the recorded epoch. `queueRemoval`: the relay did not say this (an alpha
    /// store found by the phone itself), so the old device, if the relay still lists it, is removed when it answers.
    func resetLocal(queueRemoval: Bool) async {
        _ = try? await op {
            if queueRemoval, let d = ChatHintStore.load(account: account)?.device {
                PendingRemovalStore.add(PendingRemoval(account: account, realm: realm, device: d))
            }
            client = nil; me = nil; cursorValue = ""; pending = []; pendingErrors = []
            // the store's handle is let go before its file is
            store = nil
            let path = (try? ChatFiles.storePath(account: account)) ?? ""
            if !path.isEmpty {
                try? wipeLocalChatStore(path: path)
                try? FileManager.default.removeItem(atPath: path)
            }
            Self.eraseKeychain(account)
            ChatHintStore.remove(account: account)
        }
        onChange?([], 0)
    }

    /// The store is here but its key is gone (restored from a backup, the Keychain reset): nothing here can be read.
    /// The file goes (its device as a pending removal), so chat can be set up again.
    func dropUnreadableStore() async {
        _ = try? await op {
            if let d = ChatHintStore.load(account: account)?.device {
                PendingRemovalStore.add(PendingRemoval(account: account, realm: realm, device: d))
            }
            client = nil; me = nil; cursorValue = ""; store = nil
            try? FileManager.default.removeItem(atPath: (try? ChatFiles.storePath(account: account)) ?? "")
            Self.eraseKeychain(account)
            ChatHintStore.remove(account: account)
        }
        onChange?([], 0)
    }
}
