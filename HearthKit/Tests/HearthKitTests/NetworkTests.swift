import Testing
import Foundation
@testable import HearthAPI
@testable import HearthAuth

/// A token provider that counts refreshes.
actor CountingTokens: AccessTokenProvider {
    var token = "old"
    var refreshes = 0
    func accessToken() async throws -> String? { token }
    func refreshAfter401(failed: String?) async -> String? { refreshes += 1; token = "new"; return token }
}

@Suite(.serialized) struct NetworkTests {
    let suite = try! Suite.of("example.org")

    @Test func sendsBearerAndShowsTheSentence() async throws {
        StubProtocol.reset { req, _ in
            #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer tok")
            return (403, ["Content-Type": "application/json"], json(#"{"error":"a read token may not write"}"#))
        }
        let api = SuiteAPI(client: HearthClient(suite: suite, tokens: StaticToken("tok"), session: StubProtocol.session()))
        await #expect(throws: APIError(status: 403, message: "a read token may not write", details: ["error": .string("a read token may not write")])) {
            try await api.noteDelete(id: 1)
        }
    }

    @Test func refreshesOnceAfter401() async throws {
        StubProtocol.reset { req, _ in
            if req.value(forHTTPHeaderField: "Authorization") == "Bearer old" { return (401, [:], json(#"{"error":"not signed in"}"#)) }
            return (200, [:], json(#"{"items":[{"name":"INBOX","role":"inbox","messages":2,"unseen":1}],"total":1}"#))
        }
        let tokens = CountingTokens()
        let api = SuiteAPI(client: HearthClient(suite: suite, tokens: tokens, session: StubProtocol.session()))
        let boxes = try await api.mailboxes()
        #expect(boxes.first?.unseen == 1)
        #expect(await tokens.refreshes == 1)
        #expect(StubProtocol.requests.count == 2)
    }

    @Test func multipartSendCarriesFilesAndFields() async throws {
        StubProtocol.reset { req, body in
            #expect(req.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("multipart/form-data; boundary=") == true)
            let text = String(decoding: body ?? Data(), as: UTF8.self)
            #expect(text.contains("name=\"to\"\r\n\r\na@example.org"))
            #expect(text.contains("filename=\"menu.txt\""))
            #expect(text.contains("hello file"))
            #expect(text.contains("name=\"drive_id\"\r\n\r\n57"))
            return (202, [:], json(#"{"message_id":"<x@y>","queued":"ok"}"#))
        }
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("menu.txt")
        try Data("hello file".utf8).write(to: f)
        let api = SuiteAPI(client: HearthClient(suite: suite, tokens: StaticToken("t"), session: StubProtocol.session()))
        let r = try await api.mailSend(SendMailRequest(to: ["a@example.org"], subject: "Menu", text: "see"), files: [("menu.txt", "text/plain", f)], driveIds: [57])
        #expect(r.messageId == "<x@y>")
    }

    @Test func chunkedUploadSendsEveryPart() async throws {
        StubProtocol.reset { req, body in
            let path = req.url!.path
            if req.httpMethod == "POST", path == "/api/v1/drive/uploads" {
                return (201, [:], json(#"{"upload_id":"U1","part_size":4,"parts":3}"#))
            }
            if req.httpMethod == "PUT" { return (200, [:], json(#"{"received":[1]}"#)) }
            if path.hasSuffix("/finish") { return (200, [:], json(#"{"id":77,"name":"big.bin","is_dir":false,"size":10}"#)) }
            return (404, [:], Data())
        }
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("big.bin")
        try Data("0123456789".utf8).write(to: f)
        let api = SuiteAPI(client: HearthClient(suite: suite, tokens: StaticToken("t"), session: StubProtocol.session()))
        let item = try await ChunkedUploader(api: api).upload(file: f, name: "big.bin", parent: nil)
        #expect(item.id == 77)
        let puts = StubProtocol.requests.filter { $0.httpMethod == "PUT" }.map { $0.url!.lastPathComponent }
        #expect(puts == ["1", "2", "3"])
        let startBody = String(decoding: StubProtocol.bodies[0], as: UTF8.self)
        #expect(startBody.contains(#""sha256":"84d89877f0d4041efb6bf91a16f0248f2fd573e6af05c19f96bedb9f882f7882""#))
    }

    @Test func downloadNamesTheFile() async throws {
        StubProtocol.reset { _, _ in (200, ["Content-Disposition": #"attachment; filename="a.txt""#, "Content-Type": "text/plain"], json("bytes")) }
        let api = SuiteAPI(client: HearthClient(suite: suite, tokens: StaticToken("t"), session: StubProtocol.session()))
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("dl-\(UUID().uuidString)/a.txt")
        let info = try await api.driveDownload(id: 5, to: dest)
        #expect(info.fileName == "a.txt")
        #expect(try String(contentsOf: dest, encoding: .utf8) == "bytes")
    }

    // MARK: sign-in

    @Test func discoveryRegistrationAndExchange() async throws {
        StubProtocol.reset { req, body in
            switch (req.httpMethod ?? "GET", req.url!.host!, req.url!.path) {
            case ("GET", "api.example.org", "/api/v1"):
                return (401, ["WWW-Authenticate": "Bearer"], json(#"{"error":"not signed in"}"#))
            case ("GET", "api.example.org", "/.well-known/oauth-protected-resource"):
                return (200, [:], json(#"{"resource":"https://api.example.org","authorization_servers":["https://login.example.org"]}"#))
            case ("GET", "login.example.org", "/.well-known/oauth-authorization-server"):
                return (200, [:], json(#"{"issuer":"https://login.example.org","authorization_endpoint":"https://login.example.org/oauth/authorize","token_endpoint":"https://login.example.org/oauth/token","registration_endpoint":"https://login.example.org/oauth/register","revocation_endpoint":"https://login.example.org/oauth/revoke","code_challenge_methods_supported":["S256"]}"#))
            case ("POST", "login.example.org", "/oauth/register"):
                let s = String(decoding: body ?? Data(), as: UTF8.self)
                #expect(s.contains(#""token_endpoint_auth_method":"none""#))
                #expect(s.contains("com.example.app:\\/oauth2redirect") || s.contains("com.example.app:/oauth2redirect"))
                return (201, [:], json(#"{"client_id":"app_123"}"#))
            case ("POST", "login.example.org", "/oauth/token"):
                let s = String(decoding: body ?? Data(), as: UTF8.self)
                #expect(s.contains("grant_type=authorization_code") && s.contains("code_verifier=v"))
                return (200, [:], json(#"{"access_token":"A","refresh_token":"R","expires_in":3600,"scope":"read write offline_access"}"#))
            default:
                return (404, [:], Data())
            }
        }
        let ep = OAuthEndpoints(session: StubProtocol.session())
        let found = try await ep.discover(suite)
        #expect(found.oauth.registrationEndpoint == "https://login.example.org/oauth/register")
        let id = try await ep.register(found.oauth, request: ClientRegistrationRequest(redirectUris: ["com.example.app:/oauth2redirect"], clientName: "Hearth", softwareVersion: "0.1.0", clientUri: nil))
        #expect(id == "app_123")
        let t = try await ep.exchange(found.oauth, clientId: id, code: "c", verifier: "v", redirectUri: "com.example.app:/oauth2redirect")
        #expect(t.refreshToken == "R")
    }

    @Test func registrationRefusalIsExplained() async throws {
        StubProtocol.reset { _, _ in (400, [:], json(#"{"error":"invalid_redirect_uri","error_description":"only https"}"#)) }
        let ep = OAuthEndpoints(session: StubProtocol.session())
        let meta = OAuthMetadata(issuer: "i", authorizationEndpoint: "https://l/a", tokenEndpoint: "https://l/t", registrationEndpoint: "https://l/r")
        do {
            _ = try await ep.register(meta, request: ClientRegistrationRequest(redirectUris: ["com.x.y:/oauth2redirect"], clientName: "H", softwareVersion: nil, clientUri: nil))
            Issue.record("no refusal")
        } catch let e as AuthError {
            #expect(e.message.contains(hearthdWithAppRedirects))
        }
    }

    @Test func sessionRefreshRotatesAndSignsOutOnInvalidGrant() async throws {
        nonisolated(unsafe) var refreshCalls = 0
        StubProtocol.reset { _, body in
            refreshCalls += 1
            let s = String(decoding: body ?? Data(), as: UTF8.self)
            if s.contains("refresh_token=R1") { return (200, [:], json(#"{"access_token":"A2","refresh_token":"R2","expires_in":3600}"#)) }
            return (400, [:], json(#"{"error":"invalid_grant","error_description":"the refresh token is not valid"}"#))
        }
        let memory = MemoryStore()
        let store = SessionStore(store: memory)
        let meta = OAuthMetadata(issuer: "i", authorizationEndpoint: "https://l.example.org/a", tokenEndpoint: "https://l.example.org/oauth/token")
        let now: Double = 1_000_000
        let manager = SessionManager(store: store, accountId: "acc1", endpoints: OAuthEndpoints(session: StubProtocol.session()), clock: { now })
        try await manager.signIn(StoredSession(baseDomain: "example.org", email: "a@example.org", clientId: "app_1", oauth: meta,
                                               tokens: TokenSet(accessToken: "A1", refreshToken: "R1", expiresAt: now - 1, scope: nil)))
        // expired: refreshed ahead, two callers at once share one refresh
        async let t1 = manager.accessToken()
        async let t2 = manager.refreshAfter401(failed: "A1")
        let (a, b) = try await (t1, t2)
        #expect(a == "A2" && b == "A2")
        #expect(refreshCalls == 1)
        #expect(store.session("acc1")?.tokens.refreshToken == "R2")
        // a token already replaced is not refreshed again
        #expect(await manager.refresh(failed: "A1") == "A2")
        #expect(refreshCalls == 1)
        // the login refuses R2: signed out, the Keychain item gone
        let gone = await manager.refresh(failed: "A2")
        #expect(gone == nil)
        #expect(await manager.session == nil)
        #expect(store.session("acc1") == nil)
    }

    @Test func clientIdsPerSuiteAndRedirect() {
        let store = SessionStore(store: MemoryStore())
        store.saveClientId("app_a", for: "a.org", redirect: "x:/r")
        #expect(store.clientId(for: "a.org", redirect: "x:/r") == "app_a")
        #expect(store.clientId(for: "b.org", redirect: "x:/r") == nil)
        store.forgetClientId(for: "a.org", redirect: "x:/r")
        #expect(store.clientId(for: "a.org", redirect: "x:/r") == nil)
    }

    @Test func signInModeDefaultsToPrivate() {
        #expect(SignInMode(stored: nil) == .private)
        #expect(SignInMode(stored: "safari") == .safari)
        #expect(SignInMode(stored: "x").ephemeral)
        #expect(!SignInMode.safari.ephemeral)
    }
}
