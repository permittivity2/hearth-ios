import Foundation
import HearthAPI
import HearthChat
import HearthChatKit

/// `-HearthDemoChat` (the UI tests, with `-HearthDemoSuite`): the realm's chat relay, in memory -- a Swift port of the
/// relay model hearth-chat-core's own tests use (`tests/relay-stub/relay.mjs`, the M1 contract) -- and two people on
/// it, Bob and Cat, each a real hearth-chat-core device (`ChatClient`, MLS) in this process. So the app's chat runs
/// end to end with no realm (CI): Bob starts a chat with the demo account once its phone is set up (a message
/// request), answers each message, and Bob and Cat take part in a group. The relay stores only what the app and the
/// two devices post (ciphertext). Never used otherwise.
final class DemoChat: @unchecked Sendable {
    static let shared = DemoChat()
    static let me = "annabelle.longname@example.net"
    static let bob = "bob@example.net"
    static let cat = "cat@example.net"
    static let epochLag: UInt64 = 5
    static let abilities: [Ability] = [
        ("chat-devices", "GET", "/devices"), ("chat-device-add", "POST", "/devices"), ("chat-device-remove", "DELETE", "/devices/{id}"),
        ("chat-identity", "GET", "/identity/{address}"), ("chat-identity-set", "PUT", "/identity"),
        ("chat-keypackages-upload", "POST", "/keypackages"), ("chat-keypackages-count", "GET", "/keypackages"), ("chat-keypackages-claim", "POST", "/keypackages/claim"),
        ("chat-conversations", "GET", "/conversations"), ("chat-conversation-create", "POST", "/conversations"),
        ("chat-commit", "POST", "/conversations/{id}/commits"), ("chat-proposal", "POST", "/conversations/{id}/proposals"),
        ("chat-send", "POST", "/conversations/{id}/messages"), ("chat-changes", "GET", "/changes"), ("chat-wait", "GET", "/wait"),
        ("chat-ack", "POST", "/ack"), ("chat-settings", "GET", "/settings"), ("chat-settings-set", "PUT", "/settings"),
        ("chat-lookup", "GET", "/lookup"), ("chat-requests", "GET", "/requests"),
    ].map { Ability(id: $0.0, method: $0.1, path: "/api/v1/chat" + $0.2) }

    private let lock = NSLock()
    private var seq: UInt64 = 0
    private struct Device { var account: String; var label: String; var kind: String; var revoked = false; var created = "2026-12-31T10:00:00Z" }
    private struct Member { var joined: UInt64; var left: UInt64? }
    private struct Group { var epoch: UInt64; var members: [String: Member] }
    private struct Post { var seq: UInt64; var kind: String; var gid: String; var body: String; var sender: String; var epoch: UInt64; var added: [String] = []; var removed: [String] = []; var clientId: String?; var hiddenFrom: Set<String> = [] }
    /// Devices a commit is withheld from (the made-up relay plays a fork: Bob removes the phone's device and adds it
    /// back, and the phone never hears of the removal).
    private var hideNextCommitFrom: Set<String> = []
    private struct Welcome { var seq: UInt64; var device: String; var gid: String; var body: String; var request: Bool; var sender: String }
    private var devices: [String: Device] = [:]
    private var identities: [String: [String: Any]] = [:]
    private var keyPackages: [String: (list: [String], last: String?)] = [:]
    private var groups: [String: Group] = [:]
    private var log: [Post] = []
    private var welcomes: [Welcome] = []
    private var settings: [String: (who: String, requests: Bool)] = [:]

    // MARK: the relay

    struct Answer { var status: Int; var body: [String: Any] }
    private func ok(_ b: [String: Any]) -> Answer { Answer(status: 200, body: b) }
    private func err(_ s: Int, _ e: String, _ extra: [String: Any] = [:]) -> Answer { Answer(status: s, body: ["error": e].merging(extra) { a, _ in a }) }

    private func id22() -> String {
        var b = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, 16, &b)
        return Data(b).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    private func accountDevices(_ a: String) -> [String] { devices.filter { $0.value.account == a && !$0.value.revoked }.map(\.key).sorted() }
    private func settingsOf(_ a: String) -> (who: String, requests: Bool) { settings[a] ?? ("anyone", true) }
    private func accountsOf(_ g: Group) -> Set<String> { Set(g.members.filter { $0.value.left == nil }.compactMap { devices[$0.key]?.account }) }
    private func known(_ a: String, _ b: String) -> Bool { a == b || groups.values.contains { accountsOf($0).contains(a) && accountsOf($0).contains(b) } }
    private func isMember(_ g: Group, _ d: String) -> Bool { g.members[d].map { $0.left == nil } ?? false }
    private func c(_ n: UInt64) -> String { "c1.\(n)" }
    private func parse(_ s: String?) -> UInt64 { s.flatMap { $0.hasPrefix("c1.") ? UInt64($0.dropFirst(3)) : nil } ?? 0 }

    private func welcomeAll(_ gid: String, _ sender: String, _ list: [String], _ ws: [[String: Any]], _ knownBefore: Set<String>) {
        let from = devices[sender]?.account ?? ""
        for w in ws {
            guard let d = w["device_id"] as? String, list.contains(d), let body = w["body"] as? String else { continue }
            let to = devices[d]?.account ?? ""
            let request = settingsOf(to).requests && to != from && !knownBefore.contains(to)
            seq += 1
            welcomes.append(Welcome(seq: seq, device: d, gid: gid, body: body, request: request, sender: sender))
        }
    }

    /// The relay's reset epoch (hearthd 0.147.0): in every answer, and a device is added only with `setup_epoch` equal to it.
    /// `-HearthDemoChatEpoch N` starts it at N (a relay that was reset since the phone was set up); default 1.
    let epoch: Int = {
        let a = TestHooks.arguments
        if let i = a.firstIndex(of: "-HearthDemoChatEpoch"), i + 1 < a.count, let n = Int(a[i + 1]) { return n }
        return 1
    }()
    private var bootstrapped = false

    private func resetRequired(_ sentence: String) -> Answer {
        Answer(status: 409, body: ["error": sentence, "code": "chat_reset_required", "reset_epoch": epoch])
    }

    /// A relaunch of the app in a test keeps talking to "the same relay": the phone's device and identity are put back from
    /// its hint unless `-HearthDemoChatNewRelay` says the relay lost them (then the phone must find out and reset).
    private func bootstrapFromHint() {
        guard !bootstrapped else { return }
        bootstrapped = true
        guard !TestHooks.arguments.contains("-HearthDemoChatNewRelay"),
              let d = ChatHintStore.load(account: "demo-1")?.device else { return }
        devices[d] = Device(account: Self.me, label: "iPhone", kind: "ios")
        identities[Self.me] = ["identity_key": "restored", "device_list": "restored", "updated_at": "2026-12-31T10:00:00Z"]
    }

    /// One call, as `who` (the account), from `device`.
    func handle(_ method: String, _ path: String, query: [String: String], body: [String: Any], who: String, device: String?) -> Answer {
        lock.lock(); defer { lock.unlock() }
        bootstrapFromHint()
        if method == "POST" && path == "/devices" {
            guard (body["setup_epoch"] as? Int) == epoch else {
                return resetRequired("This version of chat is out of date: update the app, then set chat up again.")
            }
        } else if let d = device, devices[d] == nil {
            return resetRequired("Chat has been reset. Set it up again.")
        }
        var a = handleInner(method, path, query: query, body: body, who: who, device: device)
        if a.status == 200 || a.status == 404 { a.body["reset_epoch"] = epoch }
        return a
    }

    private func handleInner(_ method: String, _ path: String, query: [String: String], body: [String: Any], who: String, device: String?) -> Answer {
        let me = who.lowercased()
        func dev() -> (String?, Answer?) {
            guard let d = device else { return (nil, err(400, "X-Hearth-Device names the device")) }
            guard let x = devices[d], x.account == me, !x.revoked else { return (nil, err(403, "not a device of this account")) }
            return (d, nil)
        }
        let parts = path.split(separator: "/").map(String.init)
        switch (method, path) {
        case ("POST", "/devices"):
            let id = id22()
            devices[id] = Device(account: me, label: body["label"] as? String ?? "", kind: body["kind"] as? String ?? "cli")
            return ok(["device_id": id])
        case ("GET", "/devices"):
            // the relay's own shape (mailmasker.dev, 2026-12-31): `devices`, removed ones with `revoked_at`
            return ok(["devices": devices.filter { $0.value.account == me }.sorted { $0.key < $1.key }.map { (id, d) -> [String: Any] in
                ["device_id": id, "label": d.label, "kind": d.kind, "created_at": d.created, "last_seen_at": d.created,
                 "revoked_at": d.revoked ? "2026-12-31T11:00:00Z" : NSNull(), "current": id == device]
            }])
        case ("PUT", "/identity"):
            let (_, e) = dev(); if let e { return e }
            // `-HearthDemoChat2FA`: the account has a second factor -- a NEW key needs a code (123456 here)
            if me == Self.me, TestHooks.arguments.contains("-HearthDemoChat2FA"), let old = identities[me]?["identity_key"] as? String,
               old != (body["identity_key"] as? String) {
                guard let code = body["code"] as? String else { return err(403, "setting chat up again needs a second-factor code", ["reason": "missing", "needs": "code"]) }
                if code != "123456" { return err(403, "that code is not right", ["reason": "wrong", "needs": "code"]) }
            }
            identities[me] = ["identity_key": body["identity_key"] ?? "", "device_list": body["device_list"] ?? "", "updated_at": "2026-12-31T10:00:00Z"]
            return ok(["updated_at": "2026-12-31T10:00:00Z"])
        case ("GET", "/lookup"):
            let a = (query["address"] ?? "").lowercased()
            let exists = devices.values.contains { $0.account == a } || identities[a] != nil
            let accepts = exists && (settingsOf(a).who == "anyone" || known(me, a))
            return ok(["address": a, "exists": exists, "accepts": accepts, "has_identity": identities[a] != nil])
        case ("GET", "/settings"):
            let s = settingsOf(me); return ok(["who_may_start": s.who, "message_requests": s.requests])
        case ("PUT", "/settings"):
            var s = settingsOf(me)
            if let w = body["who_may_start"] as? String { guard ["anyone", "known"].contains(w) else { return err(400, "who_may_start is anyone or known") }; s.who = w }
            if let r = body["message_requests"] as? Bool { s.requests = r }
            settings[me] = s
            return ok(["who_may_start": s.who, "message_requests": s.requests])
        case ("POST", "/keypackages"):
            let (d, e) = dev(); if let e { return e }
            var k = keyPackages[d!] ?? ([], nil)
            k.list += (body["key_packages"] as? [String]) ?? []
            if let l = body["last_resort"] as? String { k.last = l }
            keyPackages[d!] = k
            if me == Self.me { DispatchQueue.global().async { DemoChat.shared.appPublished() } }
            return ok(["count": k.list.count, "last_resort": k.last != nil])
        case ("GET", "/keypackages"):
            let (d, e) = dev(); if let e { return e }
            return ok(["count": keyPackages[d!]?.list.count ?? 0, "last_resort": keyPackages[d!]?.last != nil])
        case ("POST", "/keypackages/claim"):
            let (_, e) = dev(); if let e { return e }
            var out: [[String: Any]] = [], missing: [String] = [], refused: [String] = []
            for raw in (body["addresses"] as? [String]) ?? [] {
                let a = raw.lowercased()
                if a != me && settingsOf(a).who == "known" && !known(me, a) { refused.append(a); continue }
                let ds = accountDevices(a)
                if ds.isEmpty { missing.append(a); continue }
                for d in ds {
                    guard var k = keyPackages[d] else { continue }
                    if !k.list.isEmpty { out.append(["address": a, "device_id": d, "key_package": k.list.removeFirst(), "last_resort": false]); keyPackages[d] = k }
                    else if let l = k.last { out.append(["address": a, "device_id": d, "key_package": l, "last_resort": true]) }
                }
            }
            return ok(["key_packages": out, "missing": missing, "refused": refused])
        case ("POST", "/conversations"):
            let (d, e) = dev(); if let e { return e }
            guard let gid = body["group_id"] as? String, groups[gid] == nil else { return err(409, "that conversation exists") }
            let list = (body["devices"] as? [String]) ?? []
            let knownBefore = Set(list.compactMap { devices[$0]?.account }.filter { known(me, $0) })
            seq += 1
            var g = Group(epoch: UInt64((body["epoch"] as? Int) ?? 0), members: [d!: Member(joined: seq, left: nil)])
            for x in list { g.members[x] = Member(joined: seq, left: nil) }
            groups[gid] = g
            let s = seq
            welcomeAll(gid, d!, list, (body["welcomes"] as? [[String: Any]]) ?? [], knownBefore)
            return ok(["group_id": gid, "epoch": g.epoch, "seq": c(s)])
        case ("POST", _) where parts.count == 3 && parts[0] == "conversations" && ["commits", "proposals", "messages"].contains(parts[2]):
            let (d, e) = dev(); if let e { return e }
            let gid = parts[1]
            guard var g = groups[gid], isMember(g, d!) else { return err(403, "not a member of that conversation") }
            let epoch = UInt64((body["epoch"] as? Int) ?? -1)
            let b = body["body"] as? String ?? ""
            switch parts[2] {
            case "commits":
                if epoch != g.epoch { return err(409, "the conversation moved on", ["epoch": g.epoch]) }
                let removed = (body["removed_devices"] as? [String]) ?? [], added = (body["added_devices"] as? [String]) ?? []
                if removed.contains(d!) { return err(400, "a commit removes the poster with a proposal (leave), never itself") }
                let knownBefore = Set(added.compactMap { devices[$0]?.account }.filter { known(me, $0) })
                seq += 1
                let s = seq
                log.append(Post(seq: s, kind: "commit", gid: gid, body: b, sender: d!, epoch: g.epoch, added: added, removed: removed, hiddenFrom: hideNextCommitFrom))
                hideNextCommitFrom = []
                for x in removed { if g.members[x]?.left == nil { g.members[x]?.left = s } }
                for x in added { g.members[x] = Member(joined: s, left: nil) }
                g.epoch += 1
                groups[gid] = g
                welcomeAll(gid, d!, added, (body["welcomes"] as? [[String: Any]]) ?? [], knownBefore)
                return ok(["epoch": g.epoch, "seq": c(s)])
            case "proposals":
                if epoch != g.epoch { return err(409, "the conversation moved on", ["epoch": g.epoch]) }
                seq += 1
                log.append(Post(seq: seq, kind: "proposal", gid: gid, body: b, sender: d!, epoch: epoch))
                return ok(["seq": c(seq)])
            default:
                if epoch > g.epoch || epoch + Self.epochLag < g.epoch { return err(409, "the conversation moved on", ["epoch": g.epoch]) }
                let cid = body["client_id"] as? String
                if let cid, let dup = log.first(where: { $0.sender == d && $0.clientId == cid }) { return ok(["seq": c(dup.seq)]) }
                seq += 1
                log.append(Post(seq: seq, kind: "app", gid: gid, body: b, sender: d!, epoch: epoch, clientId: cid))
                return ok(["seq": c(seq)])
            }
        case ("GET", "/changes"), ("GET", "/wait"):
            let (d, e) = dev(); if let e { return e }
            return ok(page(d!, since: query["since"], limit: Int(query["limit"] ?? "200") ?? 200))
        case ("POST", "/ack"):
            let (_, e) = dev(); if let e { return e }
            return ok(["acked": body["cursor"] ?? ""])
        case ("GET", "/requests"):
            return ok(["items": []])
        default:
            if method == "GET", parts.first == "identity", parts.count == 2 {
                let a = (parts[1].removingPercentEncoding ?? parts[1]).lowercased()
                guard let i = identities[a] else { return err(404, "no chat identity for that address") }
                return ok(i.merging(["address": a]) { x, _ in x })
            }
            if method == "DELETE", parts.first == "devices", parts.count == 2 {
                guard devices[parts[1]]?.account == me else { return err(404, "no such device") }
                devices[parts[1]]?.revoked = true
                // a removed device is out of every conversation (the relay's cascade)
                for (gid, var g) in groups where g.members[parts[1]]?.left == nil && g.members[parts[1]] != nil { g.members[parts[1]]?.left = seq; groups[gid] = g }
                return ok(["device_id": parts[1], "revoked_at": "2026-12-31T11:00:00Z"])
            }
            if method == "POST", parts.first == "requests", parts.count == 3 { return ok(["state": parts[2]]) }
            return err(404, "no such ability: \(method) \(path)")
        }
    }

    private func page(_ d: String, since: String?, limit: Int) -> [String: Any] {
        let from = parse(since)
        var items: [(UInt64, [String: Any])] = []
        for x in log where x.seq > from && x.sender != d && !x.hiddenFrom.contains(d) {
            guard let g = groups[x.gid], let m = g.members[d], x.seq > m.joined, m.left.map({ x.seq <= $0 }) ?? true else { continue }
            var it: [String: Any] = ["seq": c(x.seq), "kind": x.kind, "group_id": x.gid, "body": x.body, "sender_device": x.sender, "epoch": x.epoch, "created_at": ""]
            if x.kind == "commit" { it["added_devices"] = x.added; it["removed_devices"] = x.removed }
            items.append((x.seq, it))
        }
        // a removed-then-added device (the fork above) gets its new Welcome even though it never saw the removal
        for w in welcomes where w.device == d && w.seq > from {
            items.append((w.seq, ["seq": c(w.seq), "kind": "welcome", "group_id": w.gid, "body": w.body, "sender_device": w.sender, "request": w.request, "created_at": ""]))
        }
        items.sort { $0.0 < $1.0 }
        let p = Array(items.prefix(limit))
        return ["items": p.map(\.1), "cursor": p.last?.1["seq"] as? String ?? (since?.isEmpty == false ? since! : c(from)), "more": items.count > limit]
    }

    /// Whether anything waits for `device` after `since` (the long poll's check).
    func hasItems(_ device: String, since: String?) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return !((page(device, since: since, limit: 1)["items"] as? [Any]) ?? []).isEmpty
    }

    /// `-HearthDemoChatIdentityDown`: the first look-up of the app's own identity answers 500 (the realm in trouble);
    /// `-HearthDemoChatDeleteDown`: the first three device removals answer 503 (the realm unreachable).
    private var identityDownLeft = TestHooks.arguments.contains("-HearthDemoChatIdentityDown") ? 1 : 0
    private var deleteDownLeft = TestHooks.arguments.contains("-HearthDemoChatDeleteDown") ? 3 : 0
    private(set) var appDeletes = 0

    /// The app's own call (the URL protocol): `path` under /api/v1/chat.
    func app(_ method: String, _ path: String, query: [String: String], body: Data, device: String?) -> (Int, Data) {
        let b = ((try? JSONSerialization.jsonObject(with: body)) as? [String: Any]) ?? [:]
        let down: Int? = lock.withLock {
            if method == "GET" && path == "/identity/\(Self.me)" && identityDownLeft > 0 { identityDownLeft -= 1; return 500 }
            if method == "DELETE" && path.hasPrefix("/devices/") {
                if deleteDownLeft > 0 { deleteDownLeft -= 1; return 503 }
                appDeletes += 1
            }
            return nil
        }
        if let down { return (down, Data(#"{"error":"the realm is having trouble (made up)"}"#.utf8)) }
        if path == "/wait", let d = device {
            let timeout = Double(query["timeout"] ?? "2") ?? 2
            let end = Date().addingTimeInterval(min(timeout, 3))
            while Date() < end && !hasItems(d, since: query["since"]) { Thread.sleep(forTimeInterval: 0.2) }
        }
        let a = handle(method, path, query: query, body: b, who: Self.me, device: device)
        if method == "POST" && (path.hasSuffix("/messages") || path.hasSuffix("/commits") || path.hasSuffix("/proposals") || path == "/conversations") && a.status == 200 {
            peersLater()
        }
        return (a.status, (try? JSONSerialization.data(withJSONObject: a.body)) ?? Data("{}".utf8))
    }

    // MARK: Bob and Cat

    final class Peer: @unchecked Sendable {
        let address: String
        var device = ""
        var client: ChatClient?
        var cursor = ""
        var answered = Set<String>()
        var greeted = Set<String>()
        var resetAsked = false
        var forkAsked: String?
        init(_ a: String) { address = a }
    }
    private let peerQueue = DispatchQueue(label: "hearth.demo.chat.peers")
    private var peers: [String: Peer] = [:]
    private var started = false

    private func call(_ p: Peer, _ method: String, _ path: String, _ body: String? = nil, query: [String: String] = [:]) -> String {
        let b = body.flatMap { ((try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any]) } ?? [:]
        let a = handle(method, path, query: query, body: b, who: p.address, device: p.device.isEmpty ? nil : p.device)
        return String(decoding: (try? JSONSerialization.data(withJSONObject: a.body)) ?? Data(), as: UTF8.self)
    }

    private func makePeer(_ a: String) -> Peer? {
        let p = Peer(a)
        p.device = RelayJSON.object(call(p, "POST", "/devices", #"{"label":"Demo phone","kind":"android","setup_epoch":\#(epoch)}"#))["device_id"] as? String ?? ""
        guard let c = try? ChatClient(address: a, deviceId: p.device) else { return nil }
        p.client = c
        _ = call(p, "PUT", "/identity", try? c.createIdentity(kind: "android", label: "Demo phone"))
        _ = call(p, "POST", "/keypackages", try? c.keyPackagesBody(count: 10))
        return p
    }

    private func trust(_ p: Peer, _ list: [String]) {
        for a in list { _ = try? p.client?.trustIdentity(address: a, answerJson: call(p, "GET", "/identity/\(a)")) }
    }

    /// The demo account's phone published its keys: Bob starts a chat with it (a message request) and says hello.
    func appPublished() {
        peerQueue.async { [self] in
            guard !started else { return }
            started = true
            // Bob set chat up again once already: his first device is still on the relay with key packages, not on his
            // signed list (a stale device the app's core leaves out of a new group, hearth-chat-core 0.1.1)
            _ = makePeer(Self.bob)
            guard let bob = makePeer(Self.bob), let cat = makePeer(Self.cat) else { return }
            peers = [Self.bob: bob, Self.cat: cat]
            guard let c = bob.client else { return }
            trust(bob, [Self.me, Self.bob])
            let claim = call(bob, "POST", "/keypackages/claim", RelayJSON.string(["addresses": [Self.me, Self.bob]]))
            guard let created = try? c.createConversation(claimJson: claim) else { return }
            _ = call(bob, "POST", "/conversations", created.bodyJson)
            if let m = try? c.sendText(groupId: created.groupId, text: "Hello from Bob. This is a demo chat on a made-up realm.", replyTo: nil) {
                _ = call(bob, "POST", "/conversations/\(created.groupId)/messages", m.bodyJson)
            }
        }
    }

    /// After the app posted: Bob and Cat take it in (a moment later, as over a network) and answer.
    func peersLater() {
        peerQueue.asyncAfter(deadline: .now() + 0.4) { [self] in
            for p in peers.values.sorted(by: { $0.address < $1.address }) { sync(p) }
        }
    }

    private func sync(_ p: Peer) {
        guard let c = p.client else { return }
        for _ in 0..<5 {
            let page = call(p, "GET", "/changes", query: ["since": p.cursor])
            guard let r = try? c.ingest(pageJson: page) else { return }
            trust(p, r.listsNeeded)
            if let cur = r.cursor { p.cursor = cur }
            for e in r.events {
                switch e {
                case let .joined(gid, _, _, _, request, _, _):
                    if request { try? c.accept(groupId: gid) }
                    if p.address == Self.cat && p.greeted.insert(gid).inserted, let m = try? c.sendText(groupId: gid, text: "Hi from Cat.", replyTo: nil) {
                        _ = call(p, "POST", "/conversations/\(gid)/messages", m.bodyJson)
                    }
                case let .message(_, _, sender, _, _, _, text, _, _, _) where p.address == Self.cat && sender.address == Self.me && (text ?? "").contains("set chat up again"):
                    p.resetAsked = true
                case let .message(gid, _, sender, _, _, _, text, _, _, _) where p.address == Self.bob && sender.address == Self.me && (text ?? "").contains("add me back") && p.forkAsked == nil:
                    p.forkAsked = gid
                case let .message(gid, _, sender, id, _, kind, _, _, _, _):
                    if p.address == Self.bob && sender.address == Self.me && (kind == "text" || kind == "reply") && p.answered.insert(id).inserted,
                       let m = try? c.sendText(groupId: gid, text: "Bob got your message.", replyTo: id) {
                        _ = call(p, "POST", "/conversations/\(gid)/messages", m.bodyJson)
                    }
                case let .proposal(gid, _, _, _):
                    if let body = try? c.commitPending(groupId: gid) {
                        let a = RelayJSON.object(call(p, "POST", "/conversations/\(gid)/commits", body))
                        if a["error"] == nil { try? c.commitAccepted(groupId: gid) } else { try? c.commitRefused(groupId: gid) }
                    }
                default: break
                }
            }
            if !r.more { break }
        }
        // Cat sets chat up again: a new device and identity, the old device left on the relay and in the group
        if p.resetAsked, let fresh = makePeer(Self.cat) { peers[Self.cat] = fresh }
        // Bob takes the phone's device out (the phone is not told: a fork, or a device removed while away) and adds it
        // back: the phone gets a Welcome for a conversation it still has
        if let gid = p.forkAsked, p.address == Self.bob {
            p.forkAsked = "done"
            let phone = lock.withLock { accountDevices(Self.me) }
            if let body = try? c.removeDevices(groupId: gid, deviceIds: phone) {
                lock.withLock { hideNextCommitFrom = Set(phone) }
                let a = RelayJSON.object(call(p, "POST", "/conversations/\(gid)/commits", body))
                if a["error"] == nil { try? c.commitAccepted(groupId: gid) } else { try? c.commitRefused(groupId: gid); return }
                trust(p, [Self.me])
                let claim = call(p, "POST", "/keypackages/claim", RelayJSON.string(["addresses": [Self.me]]))
                if let add = try? c.add(groupId: gid, claimJson: claim) {
                    let r = RelayJSON.object(call(p, "POST", "/conversations/\(gid)/commits", add))
                    if r["error"] == nil { try? c.commitAccepted(groupId: gid) } else { try? c.commitRefused(groupId: gid) }
                }
            }
        }
    }

    /// Everything the relay holds (what a capture of it would show), for the canary check of the UI tests.
    func dump() -> String {
        lock.lock(); defer { lock.unlock() }
        return log.map(\.body).joined(separator: "\n") + welcomes.map(\.body).joined(separator: "\n")
    }
}
