import Foundation
import CryptoKit

// 0.10.0: HTML mail the way Roundcube shows it (remote content blocked until Allow, placeholders of the declared size,
// the four-level Remote content setting, the outside-link check) and the entire email (hearthd 0.126.0: mail-read's
// `headers`, `headers_list`, `parts`; mail-raw; mail-part; mail-headers). The same rules as Hearth for Android 0.13.0
// (`feature/mail/HtmlMail.kt`, `RemoteContent.kt`). No UI here.

// MARK: the entire email

/// One header field as mail-read's `headers_list` gives it: the value unfolded, its encoded words decoded.
public struct MailHeaderField: Codable, Sendable, Hashable {
    public var name: String
    public var value: String
    public init(name: String, value: String) { self.name = name; self.value = value }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
        value = (try? c.decodeIfPresent(String.self, forKey: .value)) ?? ""
    }
}

/// One MIME part as mail-read's `parts` lists it (hearthd 0.126.0): `id` is the IMAP section number (`1`, `1.2`),
/// `role` text / html / attachment / multipart, `attachment` the index in `attachments`. Read leniently: a field the
/// app does not understand is nil, never a failed message.
public struct MailPart: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var parent: String?
    public var type: String?
    public var charset: String?
    public var encoding: String?
    public var size: Int64?
    public var disposition: String?
    public var filename: String?
    public var contentId: String?
    public var inline: Bool?
    public var role: String?
    public var attachment: Int?
    public var alternative: Bool?

    public init(id: String, parent: String? = nil, type: String? = nil, size: Int64? = nil, role: String? = nil, filename: String? = nil) {
        self.id = id; self.parent = parent; self.type = type; self.size = size; self.role = role; self.filename = filename
    }

    enum CodingKeys: String, CodingKey { case id, parent, type, charset, encoding, size, disposition, filename, contentId, inline, role, attachment, alternative }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func str(_ k: CodingKeys) -> String? {
            if let s = try? c.decodeIfPresent(String.self, forKey: k) { return s }
            if let i = try? c.decodeIfPresent(Int64.self, forKey: k) { return String(i) }
            return nil
        }
        func int(_ k: CodingKeys) -> Int64? {
            if let i = try? c.decodeIfPresent(Int64.self, forKey: k) { return i }
            if let s = try? c.decodeIfPresent(String.self, forKey: k) { return Int64(s) }
            return nil
        }
        func bool(_ k: CodingKeys) -> Bool? {
            guard (try? c.decodeNil(forKey: k)) == false else { return nil }
            return (try? c.decodeIfPresent(LooseBool.self, forKey: k))?.wrappedValue
        }
        id = str(.id) ?? ""
        parent = str(.parent); type = str(.type); charset = str(.charset); encoding = str(.encoding); size = int(.size)
        disposition = str(.disposition); filename = str(.filename); contentId = str(.contentId); inline = bool(.inline)
        role = str(.role); attachment = int(.attachment).map { Int($0) }; alternative = bool(.alternative)
    }

    /// How deep the part sits (`1` 0, `1.2` 1): the source view indents by it.
    public var depth: Int { max(0, id.split(separator: ".").count - 1) }
}

extension MailMessage {
    /// The header section as received (hearthd 0.126.0's `headers`), else rebuilt from `headers_list`, else nil (an
    /// older suite: the Headers view then lists the fields mail-read answers, `MailHeaders.lines`).
    public var rawHeaders: String? {
        if let h = headers, !h.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return h }
        if let l = headersList, !l.isEmpty { return l.map { "\($0.name): \($0.value)" }.joined(separator: "\n") }
        return nil
    }
}

/// The Headers view's lines when the suite gives no header block: every header field mail-read answers.
public enum MailHeaders {
    public static func lines(_ m: MailMessage) -> [(String, String)] {
        let all: [(String, String?)] = [
            ("From", m.from), ("To", m.to), ("Cc", m.cc), ("Reply-To", m.replyTo), ("Subject", m.subject), ("Date", m.date),
            ("Message-ID", m.messageId), ("In-Reply-To", m.inReplyTo), ("Delivered-To", m.deliveredTo), ("X-Original-To", m.originalTo),
            ("Size", m.size.map { "\($0) bytes" }),
        ]
        return all.compactMap { k, v in
            guard let v, !v.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            return (k, v)
        }
    }

    /// The lines of a header block that hold `q` (any case), a folded line kept with the field it continues.
    public static func filter(_ block: String, _ q: String) -> String {
        let t = q.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return block }
        var fields: [String] = []
        for line in block.split(separator: "\n", omittingEmptySubsequences: false) {
            if (line.first == " " || line.first == "\t"), !fields.isEmpty { fields[fields.count - 1] += "\n" + line }
            else { fields.append(String(line)) }
        }
        return fields.filter { $0.range(of: t, options: [.caseInsensitive, .diacriticInsensitive]) != nil }.joined(separator: "\n")
    }
}

extension AbilityIndex {
    /// mail-raw: the message as received (View source, Save .eml, Forward as attachment).
    public var hasMailRaw: Bool { has("mail-raw") }
    /// mail-part: one part's decoded bytes.
    public var hasMailPart: Bool { has("mail-part") }
    /// mail-headers: the header block alone.
    public var hasMailHeaders: Bool { has("mail-headers") }
}

extension SuiteAPI {
    /// mail-raw: the message byte for byte as an .eml (never marks it read); the suite names it `<subject>.eml`.
    public func mailRaw(uid: Int64, mailbox: String, to destination: URL) async throws -> DownloadInfo {
        try await client.download("/api/v1/mail/messages/\(uid)/raw", query: [URLQueryItem(name: "mailbox", value: mailbox)], to: destination)
    }

    /// mail-part: one part's decoded bytes (`download`: always as an attachment).
    public func mailPart(uid: Int64, mailbox: String, id: String, to destination: URL) async throws -> DownloadInfo {
        try await client.download("/api/v1/mail/messages/\(uid)/parts/\(id)",
                                  query: [URLQueryItem(name: "mailbox", value: mailbox), URLQueryItem(name: "download", value: "1")], to: destination)
    }

    /// mail-headers: `headers` and `headers_list` of a message without its body.
    public func mailHeaders(uid: Int64, mailbox: String) async throws -> MailMessage {
        try await client.get("/api/v1/mail/messages/\(uid)/headers", query: [URLQueryItem(name: "mailbox", value: mailbox)])
    }
}

/// A file's SHA-256 (hex, lower case), read in 1 MB pieces.
public enum FileDigest {
    public static func sha256(_ url: URL) throws -> String {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        var d = SHA256()
        while let chunk = try h.read(upToCount: 1 << 20), !chunk.isEmpty { d.update(data: chunk) }
        return d.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// The name an .eml of a message goes by: the suite's when it gave one, else `<subject>.eml`, else `message-<uid>.eml`.
public enum EmlName {
    public static func of(subject: String?, uid: Int64, suite: String? = nil) -> String {
        if let s = suite?.trimmingCharacters(in: .whitespaces), !s.isEmpty, s.lowercased().hasSuffix(".eml") { return s }
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t")
        let cleaned = (subject ?? "").components(separatedBy: bad).joined(separator: "_").trimmingCharacters(in: .whitespacesAndNewlines)
        let cut = String(cleaned.prefix(100)).trimmingCharacters(in: .whitespaces)
        return cut.isEmpty ? "message-\(uid).eml" : "\(cut).eml"
    }
}

// MARK: remote content

/// When a mail's remote content (images, styles, fonts) loads by itself, Roundcube's "Allow remote resources": never;
/// from my contacts (a sender in the suite's contacts, or a trusted sender); from trusted senders (the device's list,
/// filled by "Always allow from <sender>"; the default, as Roundcube's); always. Anything else waits for Allow.
public enum RemotePolicy: String, CaseIterable, Identifiable, Sendable {
    case never, contacts, trusted, always
    public static let key = "remoteContentPolicy"
    public static let `default` = RemotePolicy.trusted
    public var id: String { rawValue }
    public init(stored: String?) { self = RemotePolicy(rawValue: stored ?? "") ?? .default }
    public var title: String {
        switch self {
        case .never: String(localized: "Never")
        case .contacts: String(localized: "From my contacts")
        case .trusted: String(localized: "From trusted senders")
        case .always: String(localized: "Always")
        }
    }
}

/// How a message is shown by default (Settings, "Show messages as"): its HTML, or its plain text.
public enum ShowAs: String, CaseIterable, Identifiable, Sendable {
    case html, text
    public static let key = "showMessagesAs"
    public var id: String { rawValue }
    public init(stored: String?) { self = ShowAs(rawValue: stored ?? "") ?? .html }
    public var title: String { self == .html ? String(localized: "HTML") : String(localized: "Plain text") }
}

public enum RemoteContent {
    /// Whether the policy lets this sender's remote content load without asking, before asking the contacts.
    public static func allowedWithoutContacts(_ policy: RemotePolicy, trusted: Bool) -> Bool {
        switch policy {
        case .never: false
        case .always: true
        case .trusted, .contacts: trusted
        }
    }

    /// Whether the contacts must be asked: the policy is "from my contacts" and the sender is not trusted already.
    public static func asksContacts(_ policy: RemotePolicy, trusted: Bool) -> Bool { policy == .contacts && !trusted }

    /// Whether a contact card (its addresses) is the sender's.
    public static func matches(_ sender: String, _ emails: [String]) -> Bool {
        let s = sender.trimmingCharacters(in: .whitespaces).lowercased()
        return emails.contains { $0.trimmingCharacters(in: .whitespaces).lowercased() == s }
    }

    /// Whether one of the cards contacts-list answered for `q=<sender>` is the sender's.
    public static func isContact(_ sender: String, in cards: [Contact]) -> Bool {
        cards.contains { c in matches(sender, (c.emails ?? []).map(\.value) + [c.email].compactMap { $0 }) }
    }
}

/// A link's real destination before it opens in the browser: the host shown in the confirm sheet, and the address
/// with the tracking parameters taken off (`utm_*`, `fbclid`, `gclid`, `mc_eid`, ...). The rest of the address is left
/// as written, the fragment kept.
public enum LinkCheck {
    public struct Checked: Sendable, Hashable, Identifiable {
        public var id: String { original }
        public let original: String
        public let cleaned: String
        public let host: String
        public let removed: [String]
        public let secure: Bool
    }

    static let exact: Set<String> = [
        "fbclid", "gclid", "gclsrc", "dclid", "gbraid", "wbraid", "msclkid", "yclid", "twclid", "ttclid", "li_fat_id", "igshid", "igsh",
        "mc_eid", "mc_cid", "mkt_tok", "_hsenc", "_hsmi", "__hssc", "__hstc", "__hsfp", "hsctatracking", "_ga", "_gl", "_ke",
        "oly_anon_id", "oly_enc_id", "vero_id", "vero_conv", "rb_clickid", "s_cid", "wickedid", "ml_subscriber", "ml_subscriber_hash",
        "ss_source", "ss_campaign_id", "ss_campaign_name", "ss_email_id", "trk", "trkcampaign", "sc_campaign", "sc_channel",
        "sc_content", "sc_medium", "sc_outcome", "sc_geo", "sc_country", "ref_src", "epik", "irclickid",
        "srsltid", "zanpid", "_bta_tid", "_bta_c", "elqtrackid", "elqtrack", "elq", "elqcampaignid",
        "sfmc_id", "sfmc_activityid", "sfmc_journey_id",
    ]
    static let prefixes = ["utm_", "pk_", "piwik_", "mtm_", "matomo_", "hsa_", "stm_", "_hs", "sb_referer", "ga_", "ns_", "itm_"]

    public static func isTracking(_ name: String) -> Bool {
        let n = (name.removingPercentEncoding ?? name).lowercased()
        return exact.contains(n) || prefixes.contains { n.hasPrefix($0) }
    }

    public static func check(_ url: String) -> Checked {
        let u = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let host = (URLComponents(string: u)?.host ?? URL(string: u)?.host ?? "").lowercased()
        let secure = u.lowercased().hasPrefix("https:")
        var beforeHash = u, fragment = ""
        if let h = u.firstIndex(of: "#") { beforeHash = String(u[..<h]); fragment = String(u[h...]) }
        guard let q = beforeHash.firstIndex(of: "?") else { return Checked(original: u, cleaned: u, host: host, removed: [], secure: secure) }
        let base = String(beforeHash[..<q])
        var removed: [String] = []
        let kept = beforeHash[beforeHash.index(after: q)...].split(separator: "&").map(String.init).filter { !$0.isEmpty }.filter { p in
            let name = p.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? p
            if isTracking(name) { removed.append(name); return false }
            return true
        }
        let cleaned = base + (kept.isEmpty ? "" : "?" + kept.joined(separator: "&")) + fragment
        return Checked(original: u, cleaned: cleaned, host: host, removed: removed, secure: secure)
    }
}

// MARK: HTML mail, Roundcube's way

/// What `HTMLMail.prepare` made of a mail's HTML.
public struct PreparedMail: Sendable, Hashable {
    /// What the rewriting held back (or, with remote content allowed, what will be fetched): by kind.
    public struct Remote: Sendable, Hashable {
        public var images = 0, styles = 0, fonts = 0, backgrounds = 0, other = 0
        public var total: Int { images + styles + fonts + backgrounds + other }
    }
    /// The document the web view loads.
    public let html: String
    public let remote: Remote
    /// Tracking pixels dropped (always: they show nothing, they only tell).
    public let pixels: Int
    /// The mail sets colours of its own: shown on a light page even in dark mode.
    public let ownColours: Bool
    /// The Content-IDs the HTML names.
    public let cids: Set<String>
    /// Remote content was blocked in this rendering: the banner shows exactly then.
    public let blocked: Bool
}

extension HTMLMail {
    /// A blocked image's source: a transparent pixel (never a broken-image icon); its box comes from `placeholderStyle`.
    public static let blockedSrc = "data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7"
    /// The picture mark in a placeholder box (an inline SVG: a data: address, nothing fetched).
    public static let placeholderMark = "data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 24 24'%3E%3Cpath fill='%23a4aab0' d='M21 19V5a2 2 0 0 0-2-2H5a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h14a2 2 0 0 0 2-2zM8.5 13.5l2.5 3 3.5-4.5 4.5 6H5l3.5-4.5z'/%3E%3C/svg%3E"

    /// The colours of the page when the device is dark and the mail sets none of its own.
    public struct Colours: Sendable, Hashable {
        public var background, text, link, quote: String
        public init(background: String, text: String, link: String, quote: String) {
            self.background = background; self.text = text; self.link = link; self.quote = quote
        }
        public static let dark = Colours(background: "transparent", text: "#E8E8E8", link: "#8AB4F8", quote: "#BBBBBB")
    }

    /// The content rule list the web view carries until remote content is allowed (WKContentRuleList's JSON): every
    /// load that would leave the device is blocked, whatever slipped past the rewriting and the policy.
    /// A link the person taps is a navigation (type document): never blocked here, the app takes it (`onLink`).
    /// (WebKit's url-filter has no alternation: one rule per scheme.)
    public static let blockRules: String = {
        let types = #"["image","style-sheet","script","font","raw","svg-document","media","popup"]"#
        let rules = ["^https?:", "^wss?:", "^ftps?:", "^file:", "^gopher:"].map {
            #"{"trigger":{"url-filter":"\#($0)","resource-type":\#(types)},"action":{"type":"block"}}"#
        }
        return "[" + rules.joined(separator: ",") + "]"
    }()

    /// The JavaScript the app (never the mail: its scripts are off) runs to count what the page asked of the network.
    public static let countRemoteScript = "(function(){try{return performance.getEntriesByType('resource').map(function(e){return e.name}).filter(function(n){return /^(https?|wss?|ftp):/i.test(n)}).length}catch(e){return -1}})()"

    // the rules of Android 0.13.0's HtmlMail.kt, in NSRegularExpression
    static let opt: NSRegularExpression.Options = [.caseInsensitive, .dotMatchesLineSeparators]
    static func re(_ p: String, _ o: NSRegularExpression.Options = [.caseInsensitive]) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: o) }
    static let dropWhole = re("<(script|iframe|object|embed|applet|frameset|noembed|template|video|audio)\\b[^>]*>.*?</\\1\\s*>", opt)
    static let dropTag = re("</?(script|iframe|object|embed|applet|frame|frameset|form|base|meta|video|audio|track|portal)\\b[^>]*>")
    static let linkTag = re("<link\\b[^>]*>")
    static let handlers = re("\\s+on[a-z]+\\s*=\\s*(\"[^\"]*\"|'[^']*'|[^\\s>]+)")
    static let jsUrl = re("(href|src|action|background|formaction|xlink:href)\\s*=\\s*([\"']?)\\s*(javascript|vbscript|data:text/html)[^\"'>\\s]*\\2")
    static let anyTag = re("<([a-zA-Z][a-zA-Z0-9:-]*)\\b([^>]*)>")
    static let srcAttr = re("\\bsrc\\s*=\\s*(\"([^\"]*)\"|'([^']*)'|([^\\s>]+))")
    static let remoteAttr = re("\\s(srcset|poster|lowsrc|dynsrc|background|href|xlink:href|data|src|longdesc|action|cite|profile|manifest|icon|ping)\\s*=\\s*(\"([^\"]*)\"|'([^']*)'|([^\\s>]+))")
    static let styleAttr = re("\\bstyle\\s*=\\s*(\"([^\"]*)\"|'([^']*)')")
    static let styleBlock = re("(<style\\b[^>]*>)(.*?)(</style\\s*>)", opt)
    static let importRule = re("@import\\s+(url\\(\\s*)?(['\"]?)([^'\")\\s;]*)\\2\\s*\\)?[^;]*;?")
    static let cssUrl = re("url\\(\\s*(['\"]?)([^)'\"]*)\\1\\s*\\)")
    static let fontFace = re("@font-face\\s*\\{[^}]*\\}")
    static let darkQuery = re("prefers-color-scheme\\s*:\\s*dark")
    static let lightQuery = re("\\(\\s*prefers-color-scheme\\s*:\\s*light\\s*\\)")
    static let cidRef = re("cid:([^\"'\\s)>]+)")
    static let colourMarks = re("(\\bbgcolor\\s*=|\\bbackground(-color)?\\s*:|(?<![-\\w])color\\s*:|<font[^>]*\\bcolor\\s*=|\\btext\\s*=\\s*[\"']?#)")
    static let relAttr = re("\\brel\\s*=\\s*[\"']?([^\"'>]*)")
    static let hrefAttr = re("\\bhref\\s*=\\s*(\"([^\"]*)\"|'([^']*)'|([^\\s>]+))")
    static let remoteSet = re("\\bsrcset\\s*=\\s*[\"']?[^\"'>]*(https?:|//)")
    static let schemeRemote = re("(https?:|//)")
    static let otherRemote = re("^(ftp|ws|wss|gopher|file):")
    static let controls = re("[\\x{0000}-\\x{0020}]")
    static let srcsetSizes = re("\\s(srcset|sizes)\\s*=\\s*(\"[^\"]*\"|'[^']*'|[^\\s>]+)")
    static let classAttr = re("\\sclass\\s*=\\s*(\"[^\"]*\"|'[^']*'|[^\\s>]+)")
    static let headTag = re("<head\\b[^>]*>")
    static let htmlTag = re("<html\\b[^>]*>")
    static let firstContent = re("<(style|body|link|img)\\b")
    static let pxValue = re("^(\\d+(?:\\.\\d+)?)(px)?$")
    static let hiddenStyle = re("display\\s*:\\s*none|visibility\\s*:\\s*hidden")

    /// `s` with every match of `r` replaced by what `f` makes of it (groups unmatched are "").
    static func sub(_ s: String, _ r: NSRegularExpression, _ f: ([String]) -> String) -> String {
        let ns = s as NSString
        var out = ""
        var at = 0
        for m in r.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: at, length: m.range.location - at))
            let groups = (0..<m.numberOfRanges).map { i -> String in
                let r = m.range(at: i)
                return r.location == NSNotFound ? "" : ns.substring(with: r)
            }
            out += f(groups)
            at = NSMaxRange(m.range)
        }
        out += ns.substring(from: at)
        return out
    }

    static func first(_ r: NSRegularExpression, _ s: String) -> [String]? {
        let ns = s as NSString
        guard let m = r.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0..<m.numberOfRanges).map { i in m.range(at: i).location == NSNotFound ? "" : ns.substring(with: m.range(at: i)) }
    }

    static func has(_ r: NSRegularExpression, _ s: String) -> Bool { first(r, s) != nil }

    /// An address that would leave the device: http(s), protocol-relative, or another network scheme.
    public static func isRemote(_ url: String) -> Bool {
        let u = sub(url, controls) { _ in "" }
        let l = u.lowercased()
        if l.hasPrefix(cidScheme + ":") { return false }
        return l.hasPrefix("http:") || l.hasPrefix("https:") || u.hasPrefix("//") || u.hasPrefix("\\\\") || has(otherRemote, u)
    }

    /// An image of 1 or 2 pixels, or a hidden one: a tracking pixel.
    public static func isPixel(_ tag: String) -> Bool {
        func dim(_ n: String) -> Int? {
            if let g = first(re("\\b\(n)\\s*=\\s*[\"']?(\\d+)"), tag) { return Int(g[1]) }
            if let g = first(re("\(n)\\s*:\\s*(\\d+)px"), tag) { return Int(g[1]) }
            return nil
        }
        let w = dim("width"), h = dim("height")
        if let w, w <= 2, h == nil || h! <= 2 { return true }
        if w == 0 || h == 0 { return true }
        return has(hiddenStyle, tag)
    }

    static func px(_ v: String?) -> Int? {
        guard let v = v?.trimmingCharacters(in: .whitespaces), let g = first(pxValue, v), let d = Double(g[1]) else { return nil }
        return Int(d)
    }

    /// The inline style of a placeholder box: its width, its proportions, never wider than the page.
    public static func placeholderStyle(_ w: Int?, _ h: Int?, widthPercent: String? = nil) -> String {
        let width: String, ratio: String
        if let p = widthPercent {
            width = p; ratio = (w != nil && h != nil && h! > 0) ? "\(w!)/\(h!)" : "2/1"
        } else if let w, let h, w > 0, h > 0 {
            width = "\(w)px"; ratio = "\(w)/\(h)"
        } else if let w, w > 0 {
            width = "\(w)px"; ratio = "2/1"
        } else if let h, h > 0 {
            width = "\(h * 2)px"; ratio = "2/1"
        } else {
            width = "64px"; ratio = "1/1"
        }
        // a small box keeps its size (max-width:100% in a shrink-to-fit cell squeezes it to nothing); a wide one is
        // held to the page's width
        let wide = widthPercent != nil || (Int(width.replacingOccurrences(of: "px", with: "")) ?? 0) > 320
        return "width:\(width)!important;\(wide ? "max-width:100%!important;" : "min-width:\(width)!important;")height:auto!important;aspect-ratio:\(ratio)!important;display:inline-block"
    }

    /// A remote image as a neutral box of the size it declared (attributes or its style), so the layout holds: the
    /// source a transparent pixel, srcset gone, the class `hearth-blocked`. A width alone keeps it and takes a 2:1 box
    /// (as Roundcube's placeholder), a height alone a box twice as wide, neither a 64 px square; a width in % stays.
    public static func placeholder(_ tag: String) -> String {
        let style: String = first(styleAttr, tag).map { $0[2].isEmpty ? $0[3] : $0[2] } ?? ""
        func cssDim(_ n: String) -> String? {
            guard let g = first(re("(?<![-\\w])\(n)\\s*:\\s*([^;]+)"), style) else { return nil }
            var v = g[1].trimmingCharacters(in: .whitespaces)
            if v.lowercased().hasSuffix("!important") { v = String(v.dropLast(10)).trimmingCharacters(in: .whitespaces) }
            return v
        }
        func attrDim(_ n: String) -> String? { first(re("\\s\(n)\\s*=\\s*[\"']?([^\"'\\s>]+)"), tag)?[1] }
        let wCss = cssDim("width"), hCss = cssDim("height")
        let wPct = (wCss?.hasSuffix("%") ?? false) ? wCss : nil
        let w = px(wCss) ?? px(attrDim("width"))
        let h = px(hCss) ?? px(attrDim("height"))
        let box = placeholderStyle(w, h, widthPercent: wPct)
        var t = tag
        if has(srcAttr, tag) { t = sub(t, srcAttr) { _ in "src=\"\(blockedSrc)\"" } }
        else { t = sub(t, re("^<img")) { _ in "<img src=\"\(blockedSrc)\"" } }
        t = sub(t, srcsetSizes) { _ in "" }
        t = sub(t, styleAttr) { _ in "" }
        t = sub(t, classAttr) { _ in "" }
        return sub(t, re("^<img")) { _ in "<img class=\"hearth-blocked\" data-hearth-blocked=\"1\" style=\"\(box)\"" }
    }

    static func decodeCid(_ s: String) -> String {
        (s.removingPercentEncoding ?? s).trimmingCharacters(in: CharacterSet(charactersIn: "<>"))
    }

    /// The page's own style: sizes, the placeholder boxes, and the app's colours for a mail with none of its own.
    public static func pageStyle(dark: Colours?) -> String {
        var s = "html,body{margin:0;padding:0}html{-webkit-text-size-adjust:100%}body{padding:6px 2px;font:-apple-system-body;word-wrap:break-word;overflow-wrap:anywhere}"
        s += "img:not(.hearth-blocked){max-width:100%!important;height:auto!important}table{max-width:100%!important}td,th{word-break:break-word}pre{white-space:pre-wrap}"
        s += "blockquote{margin:0 0 0 4px;padding-left:10px;border-left:3px solid rgba(128,128,128,.5)}"
        s += "img.hearth-blocked{box-sizing:border-box;min-width:16px;min-height:16px;background:#e4e6e8 url(\"\(placeholderMark)\") center/18px 18px no-repeat;border:1px solid #cfd3d6;vertical-align:middle}"
        if let d = dark {
            s += "html,body{background:\(d.background)!important;color:\(d.text)!important}a{color:\(d.link)!important}blockquote{color:\(d.quote)}"
        } else {
            s += "html{background:#FFFFFF}body{color:#1C1C1E}"
        }
        return s
    }

    /// The mail's HTML made safe and private for a web view with JavaScript off (Roundcube's way; Android 0.13.0's
    /// rules): scripts, frames, objects, forms, event handlers, `javascript:` links, `<base>`, every `<meta>` of the mail
    /// and prefetch/preconnect links out; tracking pixels dropped (also after Allow). Until `allow` NOTHING remote is
    /// fetched: remote images become neutral boxes of their declared size, `srcset`/`poster`/remote `href`s on non-links
    /// go, remote style sheets, `@import`, CSS `url()`s (backgrounds, web fonts) and `background=` are taken out, and a
    /// Content-Security-Policy first in the head refuses whatever slipped past (the web view's content rule list too).
    /// `cid:` images go through the app's scheme. The mail's own dark-mode CSS (`prefers-color-scheme: dark`) is
    /// turned off: a mail with colours of its own shows on a light page, one without in `dark`'s colours when given.
    public static func prepare(_ source: String, allow: Bool, dark: Colours? = nil) -> PreparedMail {
        var h = source
        h = sub(h, dropWhole) { _ in "" }
        h = sub(h, dropTag) { _ in "" }
        h = sub(h, handlers) { _ in "" }
        h = sub(h, jsUrl) { g in "\(g[1])=\"#\"" }
        var cids = Set<String>()
        h = sub(h, cidRef) { g in
            let id = decodeCid(g[1])
            cids.insert(id)
            return "\(cidScheme):" + (id.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~@"))) ?? id)
        }
        var r = PreparedMail.Remote()
        var pixels = 0

        // <link>: a remote style sheet is kept only when allowed; every other kind (prefetch, preconnect, icon) goes
        h = sub(h, linkTag) { g in
            let tag = g[0]
            let rel = (first(relAttr, tag)?[1] ?? "").lowercased()
            let href = first(hrefAttr, tag).map { $0[2...].first { !$0.isEmpty } ?? "" } ?? ""
            if rel.split(separator: " ").contains("stylesheet") && isRemote(href) { r.styles += 1; return allow ? tag : "" }
            return ""
        }

        // CSS, in <style> blocks and style="" attributes: @import, url() (backgrounds, fonts), the mail's own dark mode off
        func css(_ text: String, inBlock: Bool) -> String {
            var c = text
            c = sub(c, importRule) { g in
                if isRemote(g[3]) { r.styles += 1; return allow ? g[0] : "" }
                return ""
            }
            c = sub(c, fontFace) { g in
                let remoteFont = cssUrl.matches(in: g[0], range: NSRange(location: 0, length: (g[0] as NSString).length)).contains { m in
                    isRemote((g[0] as NSString).substring(with: m.range(at: 2)))
                }
                if remoteFont { r.fonts += 1; return allow ? g[0] : "" }
                return g[0]
            }
            c = sub(c, cssUrl) { g in
                let u = g[2]
                let l = u.lowercased()
                if l.hasPrefix("data:") && !l.hasPrefix("data:text/html") { return g[0] }
                if l.hasPrefix(cidScheme + ":") { return g[0] }
                if isRemote(u) { r.backgrounds += 1; return allow ? g[0] : "none" }
                return "none"   // a relative address: nothing to show
            }
            if inBlock {
                c = sub(c, darkQuery) { _ in "hearth-never-dark:1" }
                c = sub(c, lightQuery) { _ in "(min-width:0px)" }
            }
            return c
        }
        h = sub(h, styleBlock) { g in g[1] + css(g[2], inBlock: true) + g[3] }

        // every tag: images to placeholders, remote attributes off, style attributes through css()
        h = sub(h, anyTag) { g in
            let name = g[1].lowercased()
            var tag = g[0]
            if name == "img" {
                if isPixel(tag) { pixels += 1; return "" }
                let src = first(srcAttr, tag).map { $0[2...].first { !$0.isEmpty } ?? "" } ?? ""
                if isRemote(src) || has(remoteSet, tag) {
                    r.images += 1
                    if !allow { return placeholder(tag) }
                }
            }
            tag = sub(tag, styleAttr) { s in
                let q = String(s[1].prefix(1))
                let v = s[2].isEmpty ? s[3] : s[2]
                return "style=\(q)\(css(v, inBlock: false).replacingOccurrences(of: q, with: ""))\(q)"
            }
            if name == "a" || name == "area" { return tag }
            if (name == "img" || name == "link") && allow { return tag }
            return sub(tag, remoteAttr) { a in
                let attr = a[1].lowercased()
                let v = a[3...].first { !$0.isEmpty } ?? ""
                let remote = attr == "srcset" ? has(schemeRemote, v) : isRemote(v)
                guard remote else { return a[0] }
                if attr == "background" { r.backgrounds += 1 } else if name != "img" { r.other += 1 }
                return allow && ["background", "srcset", "src", "poster"].contains(attr) ? a[0] : ""
            }
        }
        let own = has(colourMarks, h)
        let cid = "\(cidScheme):"
        let csp = allow
            ? "default-src 'none'; img-src * data: \(cid); style-src * 'unsafe-inline'; font-src * data:; media-src 'none'; frame-src 'none'; form-action 'none'"
            : "default-src 'none'; img-src data: \(cid); style-src 'unsafe-inline'; font-src data:; media-src 'none'; frame-src 'none'; form-action 'none'"
        let darkUsed = own ? nil : dark
        let head = "<meta http-equiv=\"Content-Security-Policy\" content=\"\(csp)\"><meta http-equiv=\"x-dns-prefetch-control\" content=\"off\">" +
            "<meta name=\"referrer\" content=\"no-referrer\"><meta name=\"color-scheme\" content=\"\(darkUsed == nil ? "light" : "dark")\">" +
            "<meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width, initial-scale=1\"><style>\(pageStyle(dark: darkUsed))</style>"
        let ns = h as NSString
        let full = NSRange(location: 0, length: ns.length)
        let contentAt = firstContent.firstMatch(in: h, range: full)?.range.location ?? Int.max
        let doc: String
        if let m = headTag.firstMatch(in: h, range: full), m.range.location < contentAt {
            doc = ns.substring(to: NSMaxRange(m.range)) + head + ns.substring(from: NSMaxRange(m.range))
        } else if let m = htmlTag.firstMatch(in: h, range: full), m.range.location < contentAt {
            doc = ns.substring(to: NSMaxRange(m.range)) + "<head>\(head)</head>" + ns.substring(from: NSMaxRange(m.range))
        } else {
            doc = "<!doctype html><html><head>\(head)</head><body>\(h)</body></html>"
        }
        return PreparedMail(html: doc, remote: r, pixels: pixels, ownColours: own, cids: cids, blocked: !allow && r.total > 0)
    }
}
