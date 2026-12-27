import Foundation
import HearthAPI

/// Holds the session, hands the API client its bearer token and refreshes it: ahead of expiry, and after a 401
/// (single flight: a second caller waits for the first refresh and gets its answer; a token already replaced is
/// not refreshed again). A refresh the login refuses (`invalid_grant`) signs the account out. One per attached account.
public actor SessionManager: AccessTokenProvider {
    public nonisolated let accountId: String
    private let store: SessionStore
    private let endpoints: OAuthEndpoints
    private let clock: @Sendable () -> Double
    private var current: StoredSession?
    private var refreshing: Task<String?, Never>?
    /// Called on the main actor when the login signs the app out (a refused refresh).
    private var onSignedOut: (@Sendable () async -> Void)?

    public init(store: SessionStore, accountId: String, endpoints: OAuthEndpoints, clock: @escaping @Sendable () -> Double = { Date().timeIntervalSince1970 }) {
        self.accountId = accountId
        self.store = store
        self.endpoints = endpoints
        self.clock = clock
        self.current = store.session(accountId)
    }

    public func setOnSignedOut(_ f: @escaping @Sendable () async -> Void) { onSignedOut = f }

    public var session: StoredSession? { current }

    public func signIn(_ s: StoredSession) throws {
        try store.save(s, for: accountId)
        current = s
    }

    public func forget() {
        store.clearSession(accountId)
        current = nil
    }

    /// Revokes the tokens at the suite's login (best effort) and forgets them.
    public func revokeAndSignOut() async {
        if let s = current {
            if let r = s.tokens.refreshToken { await endpoints.revoke(s.oauth, clientId: s.clientId, token: r, hint: "refresh_token") }
            await endpoints.revoke(s.oauth, clientId: s.clientId, token: s.tokens.accessToken, hint: "access_token")
        }
        forget()
    }

    public func accessToken() async throws -> String? {
        guard let s = current else { return nil }
        if !s.tokens.isExpired(now: clock()) { return s.tokens.accessToken }
        return await refresh(failed: s.tokens.accessToken)
    }

    public func refreshAfter401(failed: String?) async -> String? { await refresh(failed: failed) }

    /// Refreshes unless the token already differs from `failed`; the token to use, or nil when signed out.
    public func refresh(failed: String?) async -> String? {
        if let running = refreshing { return await running.value }
        guard let s = current else { return nil }
        if let failed, s.tokens.accessToken != failed { return s.tokens.accessToken }
        guard let refreshToken = s.tokens.refreshToken else { await signOutByServer(); return nil }
        let task = Task<String?, Never> { [endpoints, clock] in
            do {
                let answer = try await endpoints.refresh(s.oauth, clientId: s.clientId, refreshToken: refreshToken)
                let tokens = TokenSet.from(answer, now: clock(), keeping: refreshToken, oldScope: s.tokens.scope)
                await self.keep(tokens)
                return tokens.accessToken
            } catch let e as AuthError where e.signedOutByServer {
                await self.signOutByServer()
                return nil
            } catch {
                // the login could not be reached: keep the session, the call fails with its own words
                return nil
            }
        }
        refreshing = task
        let result = await task.value
        refreshing = nil
        return result
    }

    private func keep(_ tokens: TokenSet) {
        guard var s = current else { return }
        s.tokens = tokens
        current = s
        try? store.save(s, for: accountId)
    }

    private func signOutByServer() async {
        forget()
        await onSignedOut?()
    }
}
