import Foundation

/// One Hearth suite, named by its base domain: every address the app talks to is derived from it
/// (`api.<bd>` the API, `login.<bd>` the OAuth 2.1 authorization server, `account.<bd>` the account page).
public struct Suite: Sendable, Hashable, Codable {
    public let baseDomain: String
    public let apiBase: URL
    public let loginBase: URL
    public let accountBase: URL

    public init(baseDomain: String, apiBase: URL, loginBase: URL, accountBase: URL) {
        self.baseDomain = baseDomain
        self.apiBase = apiBase
        self.loginBase = loginBase
        self.accountBase = accountBase
    }

    /// The suite behind a base domain as typed or scanned (lower-cased, a stray scheme, path or `account.` stripped).
    public static func of(_ raw: String) throws -> Suite {
        let bd = try normalizeBaseDomain(raw)
        return Suite(
            baseDomain: bd,
            apiBase: URL(string: "https://api.\(bd)/")!,
            loginBase: URL(string: "https://login.\(bd)/")!,
            accountBase: URL(string: "https://account.\(bd)/")!
        )
    }

    /// An absolute URL for an ability path from the index (`/api/v1/...`) and its query.
    public func api(_ path: String, query: [URLQueryItem] = []) -> URL {
        var c = URLComponents(url: apiBase, resolvingAgainstBaseURL: false)!
        c.path = path.hasPrefix("/") ? path : "/" + path
        let items = query.filter { $0.value != nil }
        c.queryItems = items.isEmpty ? nil : items
        // `+` in a query value is a space to many servers: spell it out
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return c.url!
    }

    public struct InvalidDomain: LocalizedError, Sendable {
        public let raw: String
        public var errorDescription: String? { String(localized: "'\(raw)' is not a domain name") }
    }

    /// `Example.com`, `https://example.com/`, `account.example.com` -> `example.com`.
    public static func normalizeBaseDomain(_ raw: String) throws -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for scheme in ["https://", "http://"] where s.hasPrefix(scheme) { s.removeFirst(scheme.count) }
        if let i = s.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) { s = String(s[..<i]) }
        if let at = s.lastIndex(of: "@") { s = String(s[s.index(after: at)...]) }
        for prefix in ["account.", "login.", "api.", "www."] where s.hasPrefix(prefix) {
            let rest = String(s.dropFirst(prefix.count))
            if rest.contains(".") { s = rest }
        }
        guard looksLikeDomain(s) else { throw InvalidDomain(raw: raw) }
        return s
    }

    public static func looksLikeDomain(_ s: String) -> Bool {
        guard !s.isEmpty, s.count <= 253, s.contains("."), !s.hasSuffix(".") else { return false }
        return s.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { label in
            !label.isEmpty && label.count <= 63 && !label.hasPrefix("-") && !label.hasSuffix("-")
                && label.allSatisfy { ($0.isLetter || $0.isNumber || $0 == "-") && $0.isASCII }
        }
    }
}
