import Testing
import Foundation
@testable import HearthAPI
@testable import HearthAuth

@Suite struct SuiteTests {
    @Test func normalizesWhatPeopleType() throws {
        #expect(try Suite.normalizeBaseDomain("Example.COM") == "example.com")
        #expect(try Suite.normalizeBaseDomain("https://account.example.com/app") == "example.com")
        #expect(try Suite.normalizeBaseDomain("login.mailmasker.dev") == "mailmasker.dev")
        #expect(try Suite.normalizeBaseDomain("ann@example.org") == "example.org")
        #expect(try Suite.normalizeBaseDomain("api.co.uk") == "co.uk")
        #expect(throws: Suite.InvalidDomain.self) { try Suite.normalizeBaseDomain("localhost") }
        #expect(throws: Suite.InvalidDomain.self) { try Suite.normalizeBaseDomain("exa mple.com") }
    }

    @Test func derivesTheAddresses() throws {
        let s = try Suite.of("mailmasker.dev")
        #expect(s.apiBase.absoluteString == "https://api.mailmasker.dev/")
        #expect(s.api("/api/v1/mail/messages", query: [URLQueryItem(name: "q", value: "a+b c")]).absoluteString
                == "https://api.mailmasker.dev/api/v1/mail/messages?q=a%2Bb%20c")
    }
}

@Suite struct ConnectLinkTests {
    @Test func httpsLink() {
        let l = ConnectLink.parse(URL(string: "https://account.mailmasker.dev/app/connect?u=app-ios%40mailmasker.dev")!)
        #expect(l == ConnectLink(baseDomain: "mailmasker.dev", email: "app-ios@mailmasker.dev"))
    }
    @Test func schemeLink() {
        #expect(ConnectLink.parse(URL(string: "hearth://connect?bd=Example.org&u=ann@example.org")!) == ConnectLink(baseDomain: "example.org", email: "ann@example.org"))
        #expect(ConnectLink.parse(URL(string: "hearth://connect?u=ann@example.org")!)?.baseDomain == "example.org")
    }
    @Test func refusesOthers() {
        #expect(ConnectLink.parse(URL(string: "https://evil.example.com/app/connect?u=a@b.c")!) == nil)
        #expect(ConnectLink.parse(URL(string: "hearth://other?bd=example.org")!) == nil)
        #expect(ConnectLink.parse(text: "not a link") == nil)
        #expect(ConnectLink.parse(URL(string: "hearth://connect?bd=example.org&u=nonsense")!)?.email == nil)
    }
}

@Suite struct PKCETests {
    @Test func rfc7636AppendixB() {
        // the RFC's own example
        #expect(PKCE.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk") == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }
    @Test func verifierShape() {
        let p = PKCE.make()
        #expect(p.verifier.count >= 43 && p.verifier.count <= 128)
        #expect(p.verifier.allSatisfy { $0.isLetter || $0.isNumber || "-._~".contains($0) })
        #expect(PKCE.make().verifier != p.verifier)
    }

    @Test func authorizationRequestAndCallback() throws {
        let suite = try Suite.of("example.org")
        let meta = OAuthMetadata(issuer: "https://login.example.org", authorizationEndpoint: "https://login.example.org/oauth/authorize", tokenEndpoint: "https://login.example.org/oauth/token")
        let req = AuthorizationRequest(oauth: meta, suite: suite, clientId: "app_x", redirectUri: "com.example.app:/oauth2redirect", loginHint: "ann+x@example.org", pkce: PKCE(verifier: String(repeating: "a", count: 43)), state: "st")
        let items = URLComponents(url: req.url, resolvingAgainstBaseURL: false)!.queryItems!
        func v(_ n: String) -> String? { items.first { $0.name == n }?.value }
        #expect(v("code_challenge_method") == "S256")
        #expect(v("login_hint") == "ann+x@example.org")
        #expect(req.url.absoluteString.contains("ann%2Bx"))
        #expect(v("resource") == "https://api.example.org")
        #expect(v("scope") == "read write offline_access")
        #expect(req.parse(callback: URL(string: "com.example.app:/oauth2redirect?code=abc&state=st&iss=x")!) == .code("abc"))
        if case .denied = req.parse(callback: URL(string: "com.example.app:/oauth2redirect?code=abc&state=other")!) {} else { Issue.record("state mismatch accepted") }
        if case .denied(let m) = req.parse(callback: URL(string: "com.example.app:/oauth2redirect?error=access_denied&state=st")!) { #expect(m.contains("did not allow")) } else { Issue.record("denial not seen") }
    }

    @Test func redirectIsLowerCase() {
        #expect(redirectUri(forBundleId: "com.SilverLiningsLLC.hearth") == "com.silverliningsllc.hearth:/oauth2redirect")
    }
}

@Suite struct ModelTests {
    @Test func decodesTheLiveShapes() throws {
        let d = JSONCoding.decoder
        let page = try d.decode(MailPage.self, from: json(#"{"items":[{"uid":7,"from":"Ann <a@x.org>","subject":"Hi","date":"2026-12-26T10:00:00Z","flags":{"seen":1,"flagged":false},"has_attachments":true}],"mailbox":"INBOX","next":null,"total":1}"#))
        #expect(page.items[0].isSeen && page.items[0].hasAttachments && !page.items[0].isFlagged)
        let drive = try d.decode(DriveListing.self, from: json(#"{"items":[{"id":5,"parent_id":null,"name":"a.pdf","kind":"pdf","size":10,"is_dir":0,"modified":"2026-12-26T10:00:00Z"}],"total":1,"truncated":false}"#))
        #expect(drive.items[0].id == 5 && !drive.items[0].isDir)
        let notes = try d.decode(NotesList.self, from: json(#"{"notes":[{"note_id":3,"title":"T","revision":2,"pinned":true}]}"#))
        #expect(notes.notes[0].noteId == 3 && notes.notes[0].revision == 2)
        let changes = try d.decode(MailChanges.self, from: json(#"{"cursor":"abc","mailboxes":[{"changed":[{"uid":9,"seen":false,"subject":"n"}],"more":false,"name":"INBOX","total":1,"uidnext":10,"uidvalidity":1,"unseen":1}]}"#))
        #expect(changes.mailboxes[0].changed?.first?.uid == 9)
        let account = try d.decode(Account.self, from: json(#"{"account_id":36,"app":{"connect_url":"https://account.x/app/connect?u=a"},"email":"a@x.org","roles":[]}"#))
        #expect(account.app?.connectUrl?.hasPrefix("https://") == true)
        let index = try d.decode(AbilityIndex.self, from: json(#"{"hearthd":"0.111.1","version":"v1","abilities":[{"id":"mail-send","method":"POST","path":"/api/v1/mail/send","params":[{"name":"file","in":"body"}]},{"id":"chat-list","path":"/api/v1/chat/rooms"}]}"#))
        #expect(index.mailSendTakesFiles && index.hasChat && !index.hasMail)
    }

    @Test func encodesSnakeCase() throws {
        let data = try JSONCoding.encoder.encode(SendMailRequest(to: ["a@x.org"], subject: "s", text: "t", inReplyTo: "<m@x>"))
        #expect(String(decoding: data, as: UTF8.self).contains("\"in_reply_to\""))
        let up = try JSONCoding.encoder.encode(UploadStartRequest(parentId: 4, name: "n", size: 1, sha256: nil))
        #expect(String(decoding: up, as: UTF8.self).contains("\"parent_id\":4"))
    }

    @Test func searchHitTarget() {
        var hit = SearchHit()
        hit.url = "https://webmail.x/?_task=mail&_mbox=Archive&_uid=42&_action=show"
        #expect(hit.mailTarget?.mailbox == "Archive" && hit.mailTarget?.uid == 42)
    }

    @Test func dispositionNames() {
        #expect(HearthClient.fileName(ofDisposition: #"attachment; filename="caf_.txt"; filename*=UTF-8''caf%C3%A9.txt"#) == "café.txt")
        #expect(HearthClient.fileName(ofDisposition: #"attachment; filename="plain name.pdf""#) == "plain name.pdf")
        #expect(HearthClient.fileName(ofDisposition: "inline; filename=x.png") == "x.png")
        #expect(HearthClient.fileName(ofDisposition: nil) == nil)
    }

    @Test func chunkPlan() {
        let p = ChunkedUploader.plan(size: 100, partSize: 32)
        #expect(p.map(\.n) == [1, 2, 3, 4])
        #expect(p.last?.length == 4 && p.last?.offset == 96)
        #expect(ChunkedUploader.plan(size: 64, partSize: 32).count == 2)
        #expect(ChunkedUploader.plan(size: 0, partSize: 32).isEmpty)
    }

    @Test func apiErrorSentence() {
        #expect(APIError.from(status: 409, body: json(#"{"error":"the note changed meanwhile","current":5}"#)).message == "the note changed meanwhile")
        #expect(APIError.from(status: 503, body: json("<html>")).message.contains("503"))
        #expect(APIError.from(status: 404, body: nil).message == "not found")
    }
}

extension SearchHit { init() { self = try! JSONCoding.decoder.decode(SearchHit.self, from: json("{}")) } }
