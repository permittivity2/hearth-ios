import Foundation

/// A link tapped in a message, sorted by where it leads (the suite's docs/mail.md, "The click-to-block link", and
/// docs/calendar.md, "Mail links"). The suite is the CURRENT account's base domain -- never a fixed one: a link of
/// another suite is just a link.
public enum FooterLink: Equatable, Sendable {
    /// `https://login.<bd>/block/<token>`: the click-to-block footer.
    case block(token: String)
    /// `https://calendar.<bd>/app/m/<token>`: "Add this to your calendar".
    case calendar(token: String)
    /// Any other page of the suite (`<bd>` or a name under it): opened in the app's own web sheet.
    case suite(URL)
    /// Not the suite's: the browser.
    case external(URL)
    /// mailto: a new message.
    case mail(String)

    public static func classify(_ url: URL, baseDomain: String?) -> FooterLink {
        if url.scheme?.lowercased() == "mailto" {
            let s = url.absoluteString.dropFirst("mailto:".count)
            return .mail(String(s.split(separator: "?").first ?? Substring(s)).removingPercentEncoding ?? String(s))
        }
        guard let host = url.host?.lowercased(), let bd = baseDomain?.lowercased(), !bd.isEmpty,
              ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
              host == bd || host.hasSuffix("." + bd) else { return .external(url) }
        let parts = url.path.split(separator: "/").map(String.init)
        if host == "login.\(bd)", parts.count == 2, parts[0] == "block", !parts[1].isEmpty { return .block(token: parts[1]) }
        if host == "calendar.\(bd)", parts.count == 3, parts[0] == "app", parts[1] == "m", !parts[2].isEmpty { return .calendar(token: parts[2]) }
        return .suite(url)
    }

    /// The addresses of the account a message came to that a block could take: the reply identity's first, then every
    /// address of its To, Cc, Delivered-To and X-Original-To that is the account's (a masked address, an alias, a
    /// catch-all's) -- never the account's own address, which cannot be blocked. Each once, as written.
    public static func blockable(_ m: MailMessage, identities ids: MailIdentities?, own: String?) -> [String] {
        let me = (own ?? ids?.default)?.lowercased()
        var seen = Set<String>(), out: [String] = []
        let candidates = [m.replyFrom].compactMap { $0 } + [m.to, m.cc, m.deliveredTo, m.originalTo].flatMap(ReplyFrom.addresses(in:))
        for a in candidates {
            let l = a.lowercased()
            guard l != me, seen.insert(l).inserted else { continue }
            if a == m.replyFrom || (ids.map { ReplyFrom.matches(a, $0) } ?? false) { out.append(a) }
        }
        return out
    }
}

extension String {
    /// The text with every web address and mail address it holds made a link (what a mail's plain text shows).
    public func linkedRanges() -> [(range: Range<String.Index>, url: URL)] {
        guard let d = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return [] }
        let ns = self as NSString
        return d.matches(in: self, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            guard let u = m.url, let r = Range(m.range, in: self) else { return nil }
            return (r, u)
        }
    }
}
