import Foundation
import HearthAPI

/// What the app learned of a suite before signing in.
public struct DiscoveredSuite: Sendable, Hashable, Codable {
    public let suite: Suite
    public let oauth: OAuthMetadata
}

/// Discovery, registration, the token endpoint and revocation, over plain HTTPS (`docs/login.md`, "Apps and AI clients").
public struct OAuthEndpoints: Sendable {
    let session: URLSession
    public init(session: URLSession = .shared) { self.session = session }

    private func fetch(_ url: URL, method: String = "GET", body: Data? = nil, contentType: String? = nil) async throws -> (Int, Data, HTTPURLResponse) {
        var r = URLRequest(url: url)
        r.httpMethod = method
        r.httpBody = body
        r.timeoutInterval = 30
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        r.setValue("Hearth-iOS", forHTTPHeaderField: "User-Agent")
        if let contentType { r.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        do {
            let (data, response) = try await session.data(for: r)
            guard let http = response as? HTTPURLResponse else { throw AuthError("not an HTTP answer") }
            return (http.statusCode, data, http)
        } catch let e as AuthError {
            throw e
        } catch {
            throw AuthError(String(localized: "\(url.host ?? "the suite") could not be reached: \(error.localizedDescription)"))
        }
    }

    /// `GET api.<bd>/api/v1` answers like a Hearth API (401 with the API's words, or 200); the protected-resource
    /// document names the login; the login's metadata names the endpoints.
    public func discover(_ suite: Suite) async throws -> DiscoveredSuite {
        let bd = suite.baseDomain
        let (code, body, response) = try await fetch(suite.api("/api/v1"))
        let looksLikeHearth = code == 200 || (code == 401 && (APIError.from(status: 401, body: body).details?["error"] != nil
            || (response.value(forHTTPHeaderField: "WWW-Authenticate") ?? "").lowercased().hasPrefix("bearer")))
        guard looksLikeHearth else { throw AuthError(String(localized: "api.\(bd) does not answer like a Hearth suite (\(code))")) }
        var issuer = suite.loginBase.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let (rc, rbody, _) = try await fetch(suite.apiBase.appendingPathComponent(".well-known/oauth-protected-resource"))
        if rc == 200, let pr = try? JSONCoding.decoder.decode(ProtectedResource.self, from: rbody), let first = pr.authorizationServers?.first {
            issuer = first
        }
        guard let metaURL = URL(string: issuer + "/.well-known/oauth-authorization-server") else { throw AuthError("bad issuer \(issuer)") }
        let (mc, mbody, _) = try await fetch(metaURL)
        guard mc == 200, let meta = try? JSONCoding.decoder.decode(OAuthMetadata.self, from: mbody) else {
            throw AuthError(String(localized: "\(issuer) has no oauth-authorization-server document"))
        }
        if let methods = meta.codeChallengeMethodsSupported, !methods.isEmpty, !methods.contains("S256") {
            throw AuthError(String(localized: "the login does not offer PKCE S256"))
        }
        return DiscoveredSuite(suite: suite, oauth: meta)
    }

    /// RFC 7591, once per suite: a public client with the private-use redirect.
    public func register(_ oauth: OAuthMetadata, request: ClientRegistrationRequest) async throws -> String {
        guard let endpoint = oauth.registrationEndpoint, let url = URL(string: endpoint) else {
            throw AuthError(String(localized: "this suite does not take app registrations: ask its administrator to register the app"))
        }
        let (code, body, _) = try await fetch(url, method: "POST", body: try JSONCoding.encoder.encode(request), contentType: "application/json")
        if code == 200 || code == 201, let r = try? JSONCoding.decoder.decode(ClientRegistrationResponse.self, from: body) { return r.clientId }
        let err = try? JSONCoding.decoder.decode(OAuthErrorBody.self, from: body)
        let error = err?.error ?? "error_\(code)"
        let description = err?.errorDescription ?? String(localized: "the registration answered \(code)")
        throw AuthError(Self.explain(error: error, description: description, redirectUri: request.redirectUris.first ?? "", status: code))
    }

    static func explain(error: String, description: String, redirectUri: String, status: Int) -> String {
        if error == "invalid_redirect_uri" && !redirectUri.hasPrefix("https://") {
            return String(localized: "This suite's login does not accept an app's redirect address yet (\(description)). It needs hearthd \(hearthdWithAppRedirects) or newer: ask the suite's administrator to upgrade.")
        }
        if status == 429 { return String(localized: "Too many registrations from this network for now: try again in an hour (\(description)).") }
        if status == 403 { return String(localized: "This suite does not let apps register themselves: ask its administrator (\(description)).") }
        return description
    }

    public func exchange(_ oauth: OAuthMetadata, clientId: String, code: String, verifier: String, redirectUri: String) async throws -> TokenResponse {
        try await token(oauth, form: ["grant_type": "authorization_code", "code": code, "redirect_uri": redirectUri, "client_id": clientId, "code_verifier": verifier])
    }

    public func refresh(_ oauth: OAuthMetadata, clientId: String, refreshToken: String) async throws -> TokenResponse {
        try await token(oauth, form: ["grant_type": "refresh_token", "refresh_token": refreshToken, "client_id": clientId])
    }

    /// RFC 7009, best effort.
    public func revoke(_ oauth: OAuthMetadata, clientId: String, token: String, hint: String) async {
        let endpoint = oauth.revocationEndpoint ?? oauth.tokenEndpoint.replacingOccurrences(of: "/token", with: "/revoke")
        guard let url = URL(string: endpoint) else { return }
        _ = try? await fetch(url, method: "POST", body: Self.form(["token": token, "client_id": clientId, "token_type_hint": hint]), contentType: "application/x-www-form-urlencoded")
    }

    private func token(_ oauth: OAuthMetadata, form: [String: String]) async throws -> TokenResponse {
        guard let url = URL(string: oauth.tokenEndpoint) else { throw AuthError("bad token endpoint") }
        let (code, body, _) = try await fetch(url, method: "POST", body: Self.form(form), contentType: "application/x-www-form-urlencoded")
        if (200..<300).contains(code), let t = try? JSONCoding.decoder.decode(TokenResponse.self, from: body) { return t }
        let err = try? JSONCoding.decoder.decode(OAuthErrorBody.self, from: body)
        let description = err?.errorDescription ?? String(localized: "the login answered \(code)")
        throw AuthError(description, signedOutByServer: err?.error == "invalid_grant")
    }

    public static func form(_ fields: [String: String]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let s = fields.sorted { $0.key < $1.key }.map { k, v in
            "\(k.addingPercentEncoding(withAllowedCharacters: allowed) ?? k)=\(v.addingPercentEncoding(withAllowedCharacters: allowed) ?? v)"
        }.joined(separator: "&")
        return Data(s.utf8)
    }
}
