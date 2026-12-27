import Foundation

/// How an attached account is named in the mail list's header: `username@basedomain`, shortened when the header has
/// no room -- the first three characters of the username, `..`, `@`, as much of the base domain as fits, `..`, its
/// last three characters (`per..@mailmas..org`). The header lays the candidates out longest first and shows the
/// first that fits (`candidates`); `shorten` is the rule for a given number of characters.
public enum AccountLabel {
    /// `username@basedomain`: the address's local part with the suite's base domain (an account's address may be in
    /// another mail domain of the suite; the header names the suite). The base domain alone when the address is unknown.
    public static func address(email: String?, baseDomain: String) -> String {
        guard let email, let at = email.lastIndex(of: "@"), at > email.startIndex else { return baseDomain }
        return "\(email[..<at])@\(baseDomain)"
    }

    /// The label in at most `maxChars` characters where the rule allows it; the shortest form of the rule
    /// (`per..@..org`) when even that is longer.
    public static func shorten(_ label: String, toFit maxChars: Int) -> String {
        if label.count <= maxChars { return label }
        guard let at = label.lastIndex(of: "@") else { return shortenPart(label, toFit: maxChars) }
        let user = String(label[..<at]), domain = String(label[label.index(after: at)...])
        let userPart = user.count > 3 ? String(user.prefix(3)) + ".." : user
        // the whole domain still fits once the username is short
        if userPart.count + 1 + domain.count <= maxChars { return "\(userPart)@\(domain)" }
        guard domain.count > 3 else { return "\(userPart)@\(domain)" }
        let tail = String(domain.suffix(3))
        let room = maxChars - (userPart.count + 1 + 2 + tail.count)
        let keep = min(max(room, 0), domain.count - 3 - 1)
        return "\(userPart)@\(domain.prefix(keep))..\(tail)"
    }

    /// Every form from the full label down to the shortest, each shorter than the one before.
    public static func candidates(_ label: String) -> [String] {
        var out = [label]
        var n = label.count - 1
        while n >= 0 {
            let s = shorten(label, toFit: n)
            if s.count < out[out.count - 1].count { out.append(s) }
            if s.count > n { break }   // the shortest form: nothing shorter comes
            n -= 1
        }
        return out
    }

    /// A label without `@` (a base domain alone): its head, `..`, its last three characters.
    static func shortenPart(_ s: String, toFit maxChars: Int) -> String {
        guard s.count > 6 else { return s }
        let keep = max(maxChars - 5, 1)
        return "\(s.prefix(keep))..\(s.suffix(3))"
    }
}
