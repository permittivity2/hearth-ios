import Foundation
import HearthAPI

/// The connect link: `https://account.<bd>/app/connect?u=<email>` (the account page, the welcome mail, its QR) and
/// `hearth://connect?bd=<bd>&u=<email>` (the page's "Open in the Hearth app" button). Both give the suite and the address.
public struct ConnectLink: Sendable, Hashable {
    public let baseDomain: String
    public let email: String?

    public init(baseDomain: String, email: String?) { self.baseDomain = baseDomain; self.email = email }

    public static func parse(_ url: URL) -> ConnectLink? {
        guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let items = c.queryItems ?? []
        func v(_ n: String) -> String? { items.first { $0.name == n }?.value?.trimmingCharacters(in: .whitespaces) }
        let email = v("u").flatMap { looksLikeEmail($0) ? $0 : nil }
        switch c.scheme?.lowercased() {
        case "hearth":
            // hearth://connect?bd=...  (host "connect"), or hearth:connect?...
            guard c.host?.lowercased() == "connect" || c.path.lowercased().contains("connect") else { return nil }
            let bd = v("bd").flatMap { try? Suite.normalizeBaseDomain($0) } ?? email.flatMap { try? Suite.normalizeBaseDomain($0) }
            guard let bd else { return nil }
            return ConnectLink(baseDomain: bd, email: email)
        case "https":
            guard let host = c.host?.lowercased(), host.hasPrefix("account."), c.path.hasSuffix("/app/connect"),
                  let bd = try? Suite.normalizeBaseDomain(host) else { return nil }
            return ConnectLink(baseDomain: bd, email: email)
        default:
            return nil
        }
    }

    /// Text a QR held, or a person pasted.
    public static func parse(text: String) -> ConnectLink? {
        URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap(parse)
    }

    public static func looksLikeEmail(_ s: String) -> Bool {
        let parts = s.split(separator: "@", omittingEmptySubsequences: false)
        return parts.count == 2 && !parts[0].isEmpty && Suite.looksLikeDomain(String(parts[1]).lowercased())
    }
}
