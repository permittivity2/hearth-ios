import Foundation

/// What this device keeps of its chat, as values in hearth-chat-core's encrypted store (the same namespaces as the
/// web client's engine: `state`, `conv`, `msg:<conversation>`, `react:<conversation>`, `mid`, `ident`): JSON here, every
/// value encrypted by the store. Nothing of these is ever written anywhere else, logged or put in a notification.
public enum ChatNS {
    public static let state = "state"
    public static let conv = "conv"
    public static let mid = "mid"
    public static let ident = "ident"
    public static func messages(_ gid: String) -> String { "msg:\(gid)" }
    public static func reactions(_ gid: String) -> String { "react:\(gid)" }
}

/// This device: its address, its id at the relay, its label, whether its identity and key packages went out.
public struct ChatMe: Codable, Sendable, Equatable {
    public var address: String
    public var deviceId: String
    public var label: String
    public var published: Bool
    /// The `chat-identity-set` body made once (kept until it went out, so a retry sends the same key).
    public var identity: String?
    /// The account's old devices removed from the relay after this identity was published (0.1.1: setting chat up
    /// again); nil until done -- tried again at the next start.
    public var staleCleaned: Bool?
    public init(address: String, deviceId: String, label: String, published: Bool = false, identity: String? = nil) {
        self.address = address; self.deviceId = deviceId; self.label = label; self.published = published; self.identity = identity
    }
}

/// A conversation's facts the list needs (the core keeps the members and the name; this the rest).
public struct ConvMeta: Codable, Sendable, Equatable {
    public var gid: String
    public var lastTs: Double = 0
    public var unread: Int = 0
    public var preview: String = ""
    public var previewFrom: String?
    public var name: String = ""
    public var request: Bool = false
    public var inviter: String?
    public var active: Bool = true
    public var leaving: Bool = false
    public var people: [String] = []
    public var problems: String = ""
    public init(gid: String, now: Double) { self.gid = gid; lastTs = now }
}

/// One line of a thread: a message (text or reply) or a line of the app's own ("Ann joined.").
public struct StoredMessage: Codable, Sendable, Equatable, Identifiable {
    public enum State: String, Codable, Sendable { case sending, sent, failed, received }
    public var id: String
    /// Milliseconds since 1970 (the core's `ts`).
    public var ts: Double
    public var from: String?
    /// text, reply, system
    public var kind: String
    public var text: String?
    /// The message a reply answers.
    public var to: String?
    public var state: State?
    public var edited: Bool = false
    public var deleted: Bool = false
    /// The `chat-send` body while it has not gone out (the ratchet moved already: the same body is sent again).
    public var out: String?
    public var error: String?

    public init(id: String, ts: Double, from: String?, kind: String, text: String?, to: String? = nil, state: State? = nil) {
        self.id = id; self.ts = ts; self.from = from; self.kind = kind; self.text = text; self.to = to; self.state = state
    }

    public static func system(_ text: String, ts: Double) -> StoredMessage {
        StoredMessage(id: "sys-\(Int64(ts))-\(UUID().uuidString.prefix(6))", ts: ts, from: nil, kind: "system", text: text)
    }
}

/// Where a message is kept (its conversation and key), by its id.
public struct MessageWhere: Codable, Sendable, Equatable {
    public var gid: String
    public var key: String
    public init(gid: String, key: String) { self.gid = gid; self.key = key }
}

/// A reaction of one person to one message.
public struct StoredReaction: Codable, Sendable, Equatable {
    public var emoji: String
    public var from: String
    public var to: String
    public var ts: Double
    public init(emoji: String, from: String, to: String, ts: Double) { self.emoji = emoji; self.from = from; self.to = to; self.ts = ts }
}

/// What this device knows of a person's identity key (for "safety number changed").
public struct IdentSeen: Codable, Sendable, Equatable {
    public var key: String
    public var changed: Bool
    public var problem: String?
    public init(key: String, changed: Bool, problem: String? = nil) { self.key = key; self.changed = changed; self.problem = problem }
}

public enum ChatRecords {
    /// The key a thread's lines sort by: the time (15 digits of milliseconds), then the id.
    public static func messageKey(ts: Double, id: String) -> String {
        let n = Int64(max(0, ts.rounded(.down)))
        let s = String(n)
        return String(repeating: "0", count: max(0, 15 - s.count)) + s + ":" + id
    }

    public static func encode<T: Encodable>(_ v: T) -> Data { (try? JSONEncoder().encode(v)) ?? Data() }
    public static func decode<T: Decodable>(_ t: T.Type, _ d: Data?) -> T? { d.flatMap { try? JSONDecoder().decode(T.self, from: $0) } }

    public static func normalize(_ address: String) -> String { address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

    /// Whether `s` looks like an address (the web client's test).
    public static func isAddress(_ s: String) -> Bool {
        s.range(of: #"^[^\s@]+@[^\s@]+\.[^\s@]+$"#, options: .regularExpression) != nil
    }

    /// The addresses typed (commas, spaces, new lines between them), each once, never the account's own; a list of
    /// what is not an address in words.
    public static func clean(_ text: String, me: String) -> (addresses: [String], problem: String?) {
        let parts = text.split(whereSeparator: { $0 == "," || $0 == ";" || $0.isWhitespace || $0.isNewline }).map { normalize(String($0)) }.filter { !$0.isEmpty }
        var seen = Set<String>(), out: [String] = []
        for p in parts where p != normalize(me) && seen.insert(p).inserted { out.append(p) }
        let bad = out.filter { !isAddress($0) }
        if !bad.isEmpty {
            return (out, bad.count == 1 ? "\(bad[0]) is not an address." : "\(bad.joined(separator: ", ")) are not addresses.")
        }
        return (out, nil)
    }

    /// A conversation's title: its name, else the other people, else "Only you".
    public static func title(name: String, people: [String], me: String) -> String {
        if !name.isEmpty { return name }
        let others = people.filter { $0 != me }
        return others.isEmpty ? "Only you" : others.joined(separator: ", ")
    }

    /// The words when an address cannot be reached by chat (the web client's, word for word).
    public static func unreachable(_ list: [String]) -> String {
        "\(list.joined(separator: ", ")): no one there can be reached by chat. The address may not be on this realm, may not have set up chat yet, or may not take chats from you."
    }

    public static let maxPeople = 50

    /// The 60 digits as twelve groups of five (the core answers them grouped already; spaces made even).
    public static func safetyGroups(_ number: String) -> [String] {
        let digits = number.filter(\.isNumber)
        var out: [String] = []
        var i = digits.startIndex
        while i < digits.endIndex {
            let j = digits.index(i, offsetBy: 5, limitedBy: digits.endIndex) ?? digits.endIndex
            out.append(String(digits[i..<j]))
            i = j
        }
        return out
    }

    /// What the QR code holds (the web client's form, so a scanner of either reads both).
    public static func safetyQR(_ number: String) -> String { "hcsn1:" + number.filter(\.isNumber) }

    /// A day separator's words for a message at `ts` (ms), seen at `now`.
    public static func dayLabel(_ ts: Double, now: Date = Date(), calendar: Calendar = .current) -> String {
        let d = Date(timeIntervalSince1970: ts / 1000)
        if calendar.isDate(d, inSameDayAs: now) { return "Today" }
        if let y = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(d, inSameDayAs: y) { return "Yesterday" }
        let f = DateFormatter()
        f.calendar = calendar
        f.setLocalizedDateFormatFromTemplate(calendar.isDate(d, equalTo: now, toGranularity: .year) ? "EEEE d MMMM" : "d MMMM y")
        return f.string(from: d)
    }

    /// Whether two lines `a` then `b` fall on different days (a separator between them).
    public static func newDay(_ a: Double?, _ b: Double, calendar: Calendar = .current) -> Bool {
        guard let a else { return true }
        return !calendar.isDate(Date(timeIntervalSince1970: a / 1000), inSameDayAs: Date(timeIntervalSince1970: b / 1000))
    }
}

/// The alpha notice's page (the web client's `src/alpha.js` ALPHA_PAGE, word for word; the banner's sentence and the
/// link's words come from the core: `alphaNotice()`, `alphaLink()`).
public enum AlphaPage {
    public static let title = "What \"alpha\" means for Hearth Chat"
    public static let intro = "Alpha means a few friendly people use chat early, while it is still being built. Use it for messages you can afford to lose."
    public static let risksHeading = "What may go wrong"
    public static let risks = [
        "Messages can be lost. If you forget your chat passcode, the messages on that browser or phone cannot be read again.",
        "A new version may need a reset: your conversations on a device may have to start over between versions.",
        "Nobody can recover your messages for you. The server never has your passcode or a key to your messages, so the people who run it cannot bring them back.",
        "No outside security review has been done yet. Until one is, treat chat as a preview.",
        "Things can change or break without notice.",
    ]
    public static let factsHeading = "What is already true"
    public static let facts = [
        "Chat is end-to-end encrypted: only the people in a conversation can read it.",
        "The server holds only encrypted messages (ciphertext) it has no key for. It never sees what you write, a conversation\u{2019}s name, or a reaction.",
        "Your messages are also encrypted on each device, under your passcode.",
    ]
}
