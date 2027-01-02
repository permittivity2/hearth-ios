import Foundation
import CryptoKit
import HearthAPI

/// RFC 8414: what `login.<bd>/.well-known/oauth-authorization-server` answers.
public struct OAuthMetadata: Codable, Sendable, Hashable {
    public var issuer: String
    public var authorizationEndpoint: String
    public var tokenEndpoint: String
    public var registrationEndpoint: String?
    public var revocationEndpoint: String?
    public var codeChallengeMethodsSupported: [String]?
    public init(issuer: String, authorizationEndpoint: String, tokenEndpoint: String, registrationEndpoint: String? = nil, revocationEndpoint: String? = nil) {
        self.issuer = issuer; self.authorizationEndpoint = authorizationEndpoint; self.tokenEndpoint = tokenEndpoint
        self.registrationEndpoint = registrationEndpoint; self.revocationEndpoint = revocationEndpoint
    }
}

/// RFC 9728: what `api.<bd>/.well-known/oauth-protected-resource` answers.
public struct ProtectedResource: Codable, Sendable, Hashable {
    public var resource: String?
    public var authorizationServers: [String]?
}

/// RFC 7591: what the app says of itself when it registers with a suite.
public struct ClientRegistrationRequest: Codable, Sendable, Hashable {
    public var redirectUris: [String]
    public var clientName: String
    public var softwareId: String = "hearth-ios"
    public var softwareVersion: String?
    public var clientUri: String?
    public var tokenEndpointAuthMethod: String = "none"
    public var grantTypes: [String] = ["authorization_code", "refresh_token"]
    public var responseTypes: [String] = ["code"]
    public var scope: String = Scopes.asked
    public init(redirectUris: [String], clientName: String, softwareVersion: String?, clientUri: String?) {
        self.redirectUris = redirectUris; self.clientName = clientName; self.softwareVersion = softwareVersion; self.clientUri = clientUri
    }
}

public struct ClientRegistrationResponse: Codable, Sendable, Hashable {
    public var clientId: String
}

public struct TokenResponse: Codable, Sendable, Hashable {
    public var accessToken: String
    public var tokenType: String?
    public var expiresIn: Int64?
    public var refreshToken: String?
    public var scope: String?
}

struct OAuthErrorBody: Codable { var error: String?; var errorDescription: String? }

public enum Scopes {
    /// Read and write as the person, and a refresh token so a phone stays signed in.
    public static let asked = "read write offline_access"
}

/// The hearthd release whose login accepts a private-use redirect scheme for public clients.
public let hearthdWithAppRedirects = "0.106.0"

public struct AuthError: LocalizedError, Sendable, Equatable {
    public let message: String
    /// The login refused the refresh token (`invalid_grant`): the person disconnected the app, or it aged out.
    public let signedOutByServer: Bool
    public init(_ message: String, signedOutByServer: Bool = false) { self.message = message; self.signedOutByServer = signedOutByServer }
    public var errorDescription: String? { message }
}

/// PKCE (RFC 7636): a verifier of 43-128 unreserved characters and its S256 challenge.
public struct PKCE: Sendable, Hashable {
    public let verifier: String
    public let challenge: String

    public init(verifier: String) {
        self.verifier = verifier
        self.challenge = Self.challenge(for: verifier)
    }

    public static func make() -> PKCE {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return PKCE(verifier: base64url(Data(bytes)))
    }

    public static func challenge(for verifier: String) -> String {
        base64url(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    public static func base64url(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    public static func randomState() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return base64url(Data(bytes))
    }
}

/// The authorization request (`docs/login.md`): code + PKCE S256, the scopes, the API as the resource, the address
/// a connect link named as `login_hint`; `forceLogin` adds `prompt=login`.
public struct AuthorizationRequest: Sendable, Hashable {
    public let url: URL
    public let state: String
    public let pkce: PKCE
    public let redirectUri: String

    public init(oauth: OAuthMetadata, suite: Suite, clientId: String, redirectUri: String, loginHint: String?, forceLogin: Bool = false, pkce: PKCE = .make(), state: String = PKCE.randomState()) {
        var c = URLComponents(string: oauth.authorizationEndpoint)!
        var items = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "redirect_uri", value: redirectUri),
            URLQueryItem(name: "scope", value: Scopes.asked),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: pkce.challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "resource", value: suite.apiBase.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))),
        ]
        if let loginHint, !loginHint.isEmpty { items.append(URLQueryItem(name: "login_hint", value: loginHint)) }
        // "Forgot it?" (the Entry Code): ask for the password again even when the browser still has a session. A suite
        // that ignores it behaves as an ordinary sign-in.
        if forceLogin { items.append(URLQueryItem(name: "prompt", value: "login")) }
        c.queryItems = (c.queryItems ?? []) + items
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        self.url = c.url!
        self.state = state
        self.pkce = pkce
        self.redirectUri = redirectUri
    }

    public enum Outcome: Sendable, Equatable {
        case code(String)
        case denied(String)
    }

    /// Reads the redirect the login sent back: the code when the state matches, the login's refusal otherwise.
    public func parse(callback: URL) -> Outcome {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func v(_ n: String) -> String? { items.first { $0.name == n }?.value }
        if let error = v("error") {
            if error == "access_denied" { return .denied(String(localized: "You did not allow the app on the suite's consent page.")) }
            return .denied(v("error_description") ?? error)
        }
        guard v("state") == state else { return .denied(String(localized: "the sign-in answered for another request (state mismatch): try again")) }
        guard let code = v("code"), !code.isEmpty else { return .denied(String(localized: "the sign-in came back without a code")) }
        return .code(code)
    }
}

public func redirectUri(forBundleId bundleId: String) -> String { "\(bundleId.lowercased()):/oauth2redirect" }
