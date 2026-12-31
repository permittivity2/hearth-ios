import Foundation

extension NamedAddress: Codable {
    enum CodingKeys: String, CodingKey { case name, address }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let n = try? c.decodeIfPresent(String.self, forKey: .name)
        name = (n?.isEmpty ?? true) ? nil : n
        address = try c.decode(String.self, forKey: .address)
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(name, forKey: .name)
        try c.encode(address, forKey: .address)
    }

    /// `Name <address>` (the name quoted when it holds a comma or a quote), or the address alone.
    public var display: String {
        guard let n = name, !n.isEmpty else { return address }
        let needsQuotes = n.contains(where: { ",;<>@\"()".contains($0) })
        return (needsQuotes ? "\"" + n.replacingOccurrences(of: "\"", with: "\\\"") + "\"" : n) + " <" + address + ">"
    }
    /// The name when there is one, else the address.
    public var title: String { (name?.isEmpty == false ? name : nil) ?? address }
}

/// A To, Cc or Bcc line as people type or paste it, read leniently: separated by commas, semicolons or new lines;
/// names with an unquoted comma (`Gardner, Jeff <jeff@x.org>`, Outlook's way), quoted names, `<address>` alone, bare
/// addresses, (comments), RFC 2047 encoded names, `mailto:`; the same address once; stray separators ignored.
///
/// The rule: every address is found first (`<...@...>`, or a run of text with an @ outside quotes and comments); the
/// text since the previous address is its name. Text that holds no address is reported as `invalid`.
public enum AddressList {
    public struct Parsed: Sendable, Equatable {
        public var mailboxes: [NamedAddress] = []
        /// What is not an address, as typed (trimmed).
        public var invalid: [String] = []
        public var addresses: [String] { mailboxes.map(\.address) }
        public var isEmpty: Bool { mailboxes.isEmpty && invalid.isEmpty }
    }

    static let separators: Set<Character> = [",", ";", "\n", "\r"]

    private struct Token { var start: String.Index; var end: String.Index; var address: String; var angle: Bool; var comment: String? }

    public static func parse(_ text: String) -> Parsed {
        let s = text
        var tokens: [Token] = []
        var i = s.startIndex
        var quoted = false
        var depth = 0
        while i < s.endIndex {
            let ch = s[i]
            if quoted {
                if ch == "\\" { i = s.index(after: i); if i < s.endIndex { i = s.index(after: i) }; continue }
                if ch == "\"" { quoted = false }
                i = s.index(after: i); continue
            }
            if depth > 0 {
                if ch == "(" { depth += 1 } else if ch == ")" { depth -= 1 }
                i = s.index(after: i); continue
            }
            if ch == "\"" { quoted = true; i = s.index(after: i); continue }
            if ch == "(" { depth = 1; i = s.index(after: i); continue }
            if ch == "<" {
                if let gt = s[i...].firstIndex(of: ">") {
                    let inner = s[s.index(after: i)..<gt].trimmingCharacters(in: .whitespaces)
                    if inner.contains("@") {
                        tokens.append(Token(start: i, end: s.index(after: gt), address: clean(inner), angle: true))
                        i = s.index(after: gt); continue
                    }
                }
                i = s.index(after: i); continue
            }
            if !ch.isWhitespace && !separators.contains(ch) {
                // a word: an address when it holds an @
                var j = i
                while j < s.endIndex, !s[j].isWhitespace, !separators.contains(s[j]), s[j] != "<", s[j] != "\"", s[j] != "(" { j = s.index(after: j) }
                let word = String(s[i..<j])
                if word.contains("@") { tokens.append(Token(start: i, end: j, address: clean(word), angle: false)) }
                i = j; continue
            }
            i = s.index(after: i)
        }
        // a (comment) right after a bare address is its name when it has none
        for k in tokens.indices where !tokens[k].angle {
            let rest = s[tokens[k].end...]
            let trimmed = rest.drop(while: { $0 == " " || $0 == "\t" })
            if trimmed.first == "(", let close = trimmed.firstIndex(of: ")") {
                tokens[k].comment = String(trimmed[trimmed.index(after: trimmed.startIndex)..<close]).trimmingCharacters(in: .whitespaces)
                tokens[k].end = trimmed.index(after: close)
            }
        }
        var out = Parsed()
        var seen = Set<String>()
        var cursor = s.startIndex
        for t in tokens {
            var segment = String(s[cursor..<t.start])
            var name: String?
            if t.angle {
                name = cleanName(segment)
            } else {
                // a bare address: only the text after the last separator can be its name; before that, stray text
                if let sep = lastSeparator(in: segment) {
                    let before = String(segment[..<sep])
                    for piece in splitOutsideQuotes(before) where !isBlank(piece) { out.invalid.append(piece.trimmingCharacters(in: .whitespacesAndNewlines)) }
                    segment = String(segment[segment.index(after: sep)...])
                }
                name = cleanName(segment)
                // a "<" or ">" left before a bare address: a broken mailbox, not a name
                if let n = name, n.contains("<") || n.contains(">") { out.invalid.append(n); name = nil }
                if name == nil { name = t.comment.flatMap { $0.isEmpty ? nil : decodeWords($0) } }
            }
            cursor = t.end
            guard looksLikeAddress(t.address) else { out.invalid.append(t.address); continue }
            if seen.insert(t.address.lowercased()).inserted {
                out.mailboxes.append(NamedAddress(name: name == t.address ? nil : name, address: t.address))
            }
        }
        for piece in splitOutsideQuotes(String(s[cursor...])) where !isBlank(piece) {
            out.invalid.append(piece.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return out
    }

    /// Every list of a request, read again (an older outbox item may hold `Name <address>` as one entry, or a name cut
    /// at its comma): the plain addresses, and whatever is not one.
    public static func normalize(_ entries: [String]) -> Parsed { parse(entries.joined(separator: ", ")) }

    static func isBlank(_ s: String) -> Bool { s.allSatisfy { $0.isWhitespace || separators.contains($0) || $0 == "\"" } }

    static func lastSeparator(in s: String) -> String.Index? {
        var quoted = false, depth = 0
        var last: String.Index?
        var i = s.startIndex
        while i < s.endIndex {
            let ch = s[i]
            if ch == "\"" && depth == 0 { quoted.toggle() }
            else if !quoted && ch == "(" { depth += 1 } else if !quoted && ch == ")" { depth = max(0, depth - 1) }
            else if !quoted && depth == 0 && separators.contains(ch) { last = i }
            i = s.index(after: i)
        }
        return last
    }

    static func splitOutsideQuotes(_ s: String) -> [String] {
        var parts: [String] = [], cur = "", quoted = false
        for ch in s {
            if ch == "\"" { quoted.toggle() }
            if !quoted && separators.contains(ch) { parts.append(cur); cur = "" } else { cur.append(ch) }
        }
        parts.append(cur)
        return parts
    }

    static func clean(_ a: String) -> String {
        var t = a.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'<>[]")))
        if t.lowercased().hasPrefix("mailto:") { t.removeFirst(7) }
        if let q = t.firstIndex(of: "?") { t = String(t[..<q]) }
        return t.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:"))
    }

    /// A name as written before an address: separators and spaces around it off, quotes off (with their escapes),
    /// comments kept as words, encoded words decoded; nil when nothing is left.
    static func cleanName(_ raw: String) -> String? {
        var t = raw.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",;")))
        if t.hasPrefix("\""), t.hasSuffix("\""), t.count >= 2 {
            t = String(t.dropFirst().dropLast()).replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\\\", with: "\\")
        } else {
            t = t.replacingOccurrences(of: "\"", with: "")
        }
        t = decodeWords(t).trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("("), t.hasSuffix(")") { t = String(t.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces) }
        t = t.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" }).joined(separator: " ")
        return t.isEmpty ? nil : t
    }

    /// RFC 2047: `=?UTF-8?B?...?=` and `=?ISO-8859-1?Q?...?=` decoded; anything else stays.
    public static func decodeWords(_ s: String) -> String {
        guard s.contains("=?") else { return s }
        let re = try! NSRegularExpression(pattern: #"=\?([^?]+)\?([BbQq])\?([^?]*)\?="#)
        let ns = s as NSString
        var out = "", last = 0, prevWasWord = false
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            let between = ns.substring(with: NSRange(location: last, length: m.range.location - last))
            // whitespace between two encoded words is dropped
            if !(prevWasWord && between.trimmingCharacters(in: .whitespaces).isEmpty) { out += between }
            let charset = ns.substring(with: m.range(at: 1)).lowercased()
            let kind = ns.substring(with: m.range(at: 2)).uppercased()
            let payload = ns.substring(with: m.range(at: 3))
            var data: Data?
            if kind == "B" { data = Data(base64Encoded: payload, options: .ignoreUnknownCharacters) ?? Data(base64Encoded: payload + "==") }
            else {
                var bytes: [UInt8] = []
                var it = Array(payload.utf8).makeIterator()
                while let b = it.next() {
                    if b == UInt8(ascii: "_") { bytes.append(0x20) }
                    else if b == UInt8(ascii: "="), let h = it.next(), let l = it.next(), let v = UInt8(String(bytes: [h, l], encoding: .ascii) ?? "", radix: 16) { bytes.append(v) }
                    else { bytes.append(b) }
                }
                data = Data(bytes)
            }
            let enc: String.Encoding = charset.contains("8859-1") || charset.contains("latin1") ? .isoLatin1 : charset.contains("1252") ? .windowsCP1252 : .utf8
            if let d = data, let text = String(data: d, encoding: enc) { out += text } else { out += ns.substring(with: m.range) }
            last = m.range.location + m.range.length
            prevWasWord = true
        }
        out += ns.substring(from: last)
        return out
    }

    /// One @, something before it, a dotted host after it, no spaces or brackets.
    public static func looksLikeAddress(_ a: String) -> Bool {
        guard !a.contains(where: { $0.isWhitespace || "<>(),;\"[]".contains($0) || $0.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) } }) else { return false }
        let parts = a.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty else { return false }
        let host = parts[1]
        return host.contains(".") && !host.hasPrefix(".") && !host.hasSuffix(".") && !host.contains("..")
    }
}
