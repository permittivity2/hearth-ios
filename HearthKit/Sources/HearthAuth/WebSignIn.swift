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
