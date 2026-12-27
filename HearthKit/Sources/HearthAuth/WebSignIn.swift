#if os(iOS)
import Foundation
import AuthenticationServices
import UIKit
import HearthAPI

/// The browser half of the sign-in (RFC 8252): the suite's login page in `ASWebAuthenticationSession`; the app never
/// sees the password; the second factor, the trusted browsers and the consent page are the login's. The session
/// catches the redirect to `<bundle id>:/oauth2redirect` itself, so no URL scheme is registered for it.
@MainActor
public final class WebSignIn: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?
    /// Shares Safari's cookies when false (the login remembers a trusted browser); a private sheet when true.
    public var ephemeral: Bool

    public init(ephemeral: Bool = false) { self.ephemeral = ephemeral }

    /// Opens the login and waits for the redirect; nil when the person closed the sheet.
    public func run(_ request: AuthorizationRequest) async throws -> URL? {
        let scheme = String(request.redirectUri.prefix { $0 != ":" })
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<URL?, Error>) in
            let handler: ASWebAuthenticationSession.CompletionHandler = { url, error in
                if let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin { cont.resume(returning: nil); return }
                if let error { cont.resume(throwing: AuthError(error.localizedDescription)); return }
                cont.resume(returning: url)
            }
            let s: ASWebAuthenticationSession
            if #available(iOS 17.4, *) {
                s = ASWebAuthenticationSession(url: request.url, callback: .customScheme(scheme), completionHandler: handler)
            } else {
                s = ASWebAuthenticationSession(url: request.url, callbackURLScheme: scheme, completionHandler: handler)
            }
            s.presentationContextProvider = self
            s.prefersEphemeralWebBrowserSession = ephemeral
            self.session = s
            if !s.start() { cont.resume(throwing: AuthError(String(localized: "the sign-in sheet could not open"))) }
        }
    }

    public nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            return scenes.flatMap(\.windows).first { $0.isKeyWindow } ?? scenes.first.map { UIWindow(windowScene: $0) } ?? ASPresentationAnchor()
        }
    }
}
#endif

/// How the sign-in sheet opens (`ASWebAuthenticationSession.prefersEphemeralWebBrowserSession`):
/// - `private` (the default): a sheet of its own. iOS asks nothing first ("<App> Wants to Use <login> to Sign In" is
///   not shown), and nothing of Safari's is shared -- so the suite's "trust this browser" for the second factor does
///   not carry over from Safari, and the password is asked at every sign-in (the app itself stays signed in for months
///   by its refresh token, so that is once per install).
/// - `safari`: the sheet shares Safari's cookies (a browser the suite trusts skips the second factor; a live session
///   at the login skips the password), after iOS's own alert asking whether the app may use the login's address.
public enum SignInMode: String, Sendable, CaseIterable, Identifiable {
    case `private`, safari
    public var id: String { rawValue }
    public static let key = "signInMode"
    public static let `default`: SignInMode = .private
    public init(stored: String?) { self = stored.flatMap(SignInMode.init(rawValue:)) ?? .default }
    public var ephemeral: Bool { self == .private }
}
