import Foundation
import HearthAPI

/// The realm's chat relay as the app reaches it: the API door `api.<bd>/api/v1/chat/...` (`docs/chat.md` "API"),
/// bodies and answers as the JSON strings hearth-chat-core makes and takes (posted as they are, never re-encoded).
/// Every call that acts as a device names it in `X-Hearth-Device`. Nothing here logs a body.
public protocol ChatTransport: Sendable {
    /// `method` on `/api/v1/chat<path>`; the answer's body. A refusal throws `APIError` with the relay's sentence.
    func call(_ method: String, _ path: String, query: [URLQueryItem], body: String?, device: String?, timeout: TimeInterval?) async throws -> String
}

public extension ChatTransport {
    func call(_ method: String, _ path: String, query: [URLQueryItem] = [], body: String? = nil, device: String? = nil) async throws -> String {
        try await call(method, path, query: query, body: body, device: device, timeout: nil)
    }
}

/// `ChatTransport` over the app's API client (its bearer token, the refresh after a 401).
public struct RelayTransport: ChatTransport {
    public let client: HearthClient
    public init(client: HearthClient) { self.client = client }

    public func call(_ method: String, _ path: String, query: [URLQueryItem], body: String?, device: String?, timeout: TimeInterval?) async throws -> String {
        var r = client.request(method, "/api/v1/chat" + path, query: query)
        if let device { r.setValue(device, forHTTPHeaderField: "X-Hearth-Device") }
        if let body {
            r.httpBody = Data(body.utf8)
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        r.cachePolicy = .reloadIgnoringLocalCacheData
        if let timeout { r.timeoutInterval = timeout }
        let (data, _) = try await client.perform(r)
        return String(decoding: data, as: UTF8.self)
    }
}

/// The relay's answers the app reads itself (the rest goes to the core as it came).
public enum RelayJSON {
    public static func object(_ s: String) -> [String: Any] {
        ((try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any]) ?? [:]
    }
    public static func string(_ o: [String: Any]) -> String {
        (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
    /// A cursor/seq "c1.N" as its number (nil for anything else).
    public static func seq(_ s: String?) -> Int64? {
        guard let s, s.hasPrefix("c1."), let n = Int64(s.dropFirst(3)) else { return nil }
        return n
    }
    /// An address as one path segment. `Suite.api` percent-encodes the path itself (URLComponents.path), so only what
    /// would end the segment is taken out here; encoding `@` here as well made `%2540`, which the relay answered 404.
    public static func pathComponent(_ s: String) -> String {
        s.replacingOccurrences(of: "/", with: "").replacingOccurrences(of: "?", with: "").replacingOccurrences(of: "#", with: "")
    }
}

/// `chat-lookup`'s answer.
public struct ChatLookup: Sendable, Equatable {
    public var address: String
    public var exists: Bool
    public var accepts: Bool
    public var hasIdentity: Bool
    public var available: Bool?
    public init(json: String) {
        let o = RelayJSON.object(json)
        address = o["address"] as? String ?? ""
        exists = o["exists"] as? Bool ?? false
        accepts = o["accepts"] as? Bool ?? false
        hasIdentity = o["has_identity"] as? Bool ?? false
        available = o["available"] as? Bool
    }
    /// Whether a conversation can be started with it (the web client's rule).
    public var reachable: Bool { available ?? (exists && accepts && hasIdentity) }
}

/// `chat-settings`: who may start a chat with the account, message requests.
public struct ChatSettings: Sendable, Equatable {
    public enum Who: String, Sendable { case anyone, known }
    public var whoMayStart: Who
    public var messageRequests: Bool
    /// The relay's own words for the two values (`anyone`/`known`, or `anyone_in_realm`/`contacts_or_chatted`).
    public var longWords: Bool
    public init(whoMayStart: Who = .anyone, messageRequests: Bool = true, longWords: Bool = false) {
        self.whoMayStart = whoMayStart; self.messageRequests = messageRequests; self.longWords = longWords
    }
    public init(json: String) {
        let o = RelayJSON.object(json)
        let w = o["who_may_start"] as? String ?? "anyone"
        whoMayStart = (w == "known" || w == "contacts_or_chatted") ? .known : .anyone
        messageRequests = o["message_requests"] as? Bool ?? true
        longWords = w.contains("_")
    }
    /// The body of `chat-settings-set` for a change to `who` and/or `requests`.
    public func body(who: Who?, requests: Bool?) -> String {
        var o: [String: Any] = [:]
        if let who { o["who_may_start"] = longWords ? (who == .known ? "contacts_or_chatted" : "anyone_in_realm") : who.rawValue }
        if let requests { o["message_requests"] = requests }
        return RelayJSON.string(o)
    }
}

/// One of the account's chat devices (`chat-devices`).
public struct ChatDeviceRow: Sendable, Equatable, Identifiable {
    public var id: String
    public var label: String
    public var kind: String
    public var lastSeen: String?
    public var current: Bool
    public static func list(_ json: String, me: String?) -> [ChatDeviceRow] {
        let o = RelayJSON.object(json)
        let rows = (o["devices"] as? [[String: Any]]) ?? (o["items"] as? [[String: Any]]) ?? []
        return rows.compactMap { d in
            // a removed device (`revoked_at` set) is no longer one of the account's devices
            guard let id = d["device_id"] as? String, d["revoked_at"] == nil || d["revoked_at"] is NSNull else { return nil }
            return ChatDeviceRow(id: id, label: d["label"] as? String ?? "", kind: d["kind"] as? String ?? "",
                                 lastSeen: d["last_seen_at"] as? String ?? d["last_seen"] as? String, current: id == me)
        }
    }
}

/// Setting chat up again (hearth-chat-core 0.1.1, `docs/mobile-bindings.md` "Setting chat up again"): a new identity
/// leaves the account's old devices on the relay, and other clients skip them (or refuse a chat with an account that
/// has none left). Right after the new identity is published: `chat-devices` as it comes -> the core's
/// `staleOwnDevices(devicesJson:)` -> `chat-device-remove` for each. A failure throws (the app tries again at the next
/// start; nothing is marked done).
public enum StaleCleanup {
    /// The ids removed. `stale` is the core's `staleOwnDevices`, handed the relay's answer unchanged.
    public static func run(relay: any ChatTransport, device: String, stale: (String) throws -> [String]) async throws -> [String] {
        let answer = try await relay.call("GET", "/devices", device: device)
        let ids = try stale(answer)
        var removed: [String] = []
        for id in ids where id != device {
            do {
                _ = try await relay.call("DELETE", "/devices/\(id)", device: device)
            } catch let e as APIError where e.status == 404 {
                // gone already
            }
            removed.append(id)
        }
        return removed
    }
}

/// The words for what the core says about stale devices (the coordinator's wording, 2026-12-31).
public enum StaleWords {
    /// `ChatError.Core`'s reason "<address> has no current chat device: ..." in plain words, or nil for another reason.
    public static func coreReason(_ reason: String) -> String? {
        guard let r = reason.range(of: " has no current chat device") else { return nil }
        let a = String(reason[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
        return "\(a) has not set chat up again on any current device."
    }

    /// The information line for an account one of whose old devices was left out of a conversation.
    public static func leftOut(_ address: String) -> String { "\(address) has an old device that was left out." }

    /// The addresses of `deviceIds` (skipped devices) by the claim answer they came from (`key_packages[].device_id`).
    public static func addresses(of deviceIds: [String], claim: String) -> [String] {
        let rows = (RelayJSON.object(claim)["key_packages"] as? [[String: Any]]) ?? []
        var byDevice: [String: String] = [:]
        for r in rows { if let d = r["device_id"] as? String, let a = r["address"] as? String { byDevice[d] = a } }
        var seen = Set<String>()
        return deviceIds.compactMap { byDevice[$0] ?? ($0.contains("@") ? $0 : nil) }.filter { seen.insert($0).inserted }
    }

    /// `skipped_devices` of an `add` commit body (informative; the relay ignores it).
    public static func skipped(inCommitBody body: String) -> [String] {
        (RelayJSON.object(body)["skipped_devices"] as? [String]) ?? []
    }
}

/// Whether the account has a chat identity already (`chat-identity` of its own address). Three answers, never two:
/// only a 404 means none; any other failure is unknown, and first use must not go on then (it would replace an
/// identity the person has elsewhere without the warning -- review 4, finding 3).
public enum IdentityCheck: Sendable, Equatable {
    case exists
    case none
    case unknown(String)

    public static let unknownWords = "Could not check whether chat is already set up on this account: try again."

    public static func run(relay: any ChatTransport, address: String) async -> IdentityCheck {
        do {
            _ = try await relay.call("GET", "/identity/" + RelayJSON.pathComponent(address))
            return .exists
        } catch let e as APIError where e.status == 404 {
            return .none
        } catch is CancellationError {
            return .unknown("cancelled")
        } catch {
            return .unknown(userMessage(error))
        }
    }
}

/// A chat device this phone no longer holds but the realm may still list: chat forgotten (or erased after wrong
/// passcodes, or left over from an earlier install) while the realm could not be told. Kept outside the chat store
/// (it is erased) until `chat-device-remove` answers (review 4, findings 4 and 8).
public struct PendingRemoval: Codable, Sendable, Equatable, Hashable {
    public var account: String
    public var realm: String
    public var device: String
    public init(account: String, realm: String, device: String) { self.account = account; self.realm = realm; self.device = device }
}

public enum PendingRemovals {
    /// Tries each removal; answers the ones still pending. Done: the relay removed it (2xx) or does not know it (404),
    /// or it was removed already. Anything else (offline, 5xx, a refused token) waits for the next try.
    public static func retry(_ list: [PendingRemoval], relay: (PendingRemoval) -> (any ChatTransport)?) async -> [PendingRemoval] {
        var left: [PendingRemoval] = []
        for p in list {
            guard let r = relay(p) else { left.append(p); continue }
            do {
                _ = try await r.call("DELETE", "/devices/\(p.device)")
            } catch let e as APIError where e.status == 404 || e.status == 410 || ResetRule.signal(for: e) != nil {
                // gone already (or the realm was reset: it has no such device any more)
            } catch {
                left.append(p)
            }
        }
        return left
    }
}

/// The name a chat device suggests for itself: a kind of device, never its model or the person's name (review 4,
/// finding 11); the person may change it at first use.
public enum ChatDeviceLabel {
    public static func suggested(isPad: Bool) -> String { isPad ? "iPad" : "iPhone" }
}

/// The relay's refusals of hearthd 0.144.0 in the app's words (the relay's own sentence kept where it says more).
public enum RelayWords {
    /// `retry_after` of the answer (seconds), if it said one.
    public static func retryAfter(_ e: APIError) -> Int? {
        switch e.details?["retry_after"] {
        case .number(let n)?: return Int(n.rounded(.up))
        case .string(let s)?: return Int(s)
        default: return nil
        }
    }

    /// "in 1 minute", "in 5 minutes", "in a moment".
    public static func wait(_ seconds: Int?) -> String {
        guard let s = seconds, s > 0 else { return "in a moment" }
        if s < 60 { return s == 1 ? "in 1 second" : "in \(s) seconds" }
        let m = Int((Double(s) / 60).rounded(.up))
        if m < 60 { return m == 1 ? "in 1 minute" : "in \(m) minutes" }
        let h = Int((Double(m) / 60).rounded(.up))
        return h == 1 ? "in 1 hour" : "in \(h) hours"
    }

    /// A 403 of `chat-identity-set` that asks for a second-factor code.
    public static func needsCode(_ e: APIError) -> Bool {
        if case .string(let n)? = e.details?["needs"] { return n == "code" }
        return false
    }

    public static func codeReason(_ e: APIError) -> String {
        if case .string(let r)? = e.details?["reason"] { return r }
        return "missing"
    }

    /// What the code box says for each reason.
    public static func codeWords(_ reason: String) -> String {
        switch reason {
        case "wrong": return "That code is not right. Type the code your authenticator app shows now, a code mailed to you for this session, or a recovery code."
        case "reused": return "That code was used already. Wait for the next code of your authenticator app."
        case "expired": return "That code has expired. Type a new one."
        default: return "Your account has a second factor, so setting chat up again needs a code: the six digits your authenticator app shows, a code mailed to you for this session, or a recovery code."
        }
    }

    /// A 429 of `chat-identity-set` on an account without a second factor.
    public static func identityReplaceLimited(_ e: APIError) -> String {
        "Setting chat up again (a new chat identity) is limited to once an hour on an account without a second factor. Try again \(wait(retryAfter(e)))."
    }

    /// Any refusal the chat screens show: the relay's sentence, with the wait for a 429 and plain words for a 413.
    public static func say(_ e: APIError) -> String {
        switch e.status {
        case 413: return "This message is too large to send (the realm takes 256 KiB at most)."
        case 429: return "\(e.message.hasSuffix(".") ? e.message : e.message + ".") Try again \(wait(retryAfter(e)))."
        default: return e.message
        }
    }
}
