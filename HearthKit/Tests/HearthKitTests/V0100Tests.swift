import Testing
import Foundation
@testable import HearthAPI

/// 0.10.0: HTML mail the way Roundcube shows it (Android 0.13.0's rules) and the entire email (hearthd 0.126.0).
struct V0100Tests {
    static let amazon: String = {
        let url = Bundle.module.url(forResource: "amazon-shipped", withExtension: "html", subdirectory: "Fixtures")!
        return try! String(contentsOf: url, encoding: .utf8)
    }()

    /// Every address in the page that is not an anchor's or area's href (links are tapped, never fetched).
    static func fetchable(_ html: String) -> [String] {
        let noLinks = HTMLMail.sub(html, HTMLMail.re("<(a|area)\\b[^>]*>")) { g in "<\(g[1])>" }
        let r = HTMLMail.re("(https?:)?//[A-Za-z0-9.-]+\\.[A-Za-z]{2,}[^\\s\"')>]*")
        let ns = noLinks as NSString
        return r.matches(in: noLinks, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }
            .filter { !$0.hasPrefix("http://www.w3.org") && !$0.contains("schemas-microsoft-com") }
    }

    static func count(_ needle: String, _ s: String) -> Int { s.components(separatedBy: needle).count - 1 }

    // MARK: 1 remote content

    @Test func theAmazonMailLeavesNothingFetchableUntilAllowed() {
        let p = HTMLMail.prepare(Self.amazon, allow: false)
        #expect(p.blocked)
        let left = Self.fetchable(p.html)
        #expect(left.isEmpty, "nothing remote may stay: \(left.prefix(5))")
        #expect(!p.html.contains("m.media-amazon.com"))
        // its 13 images: 2 tracking pixels 1x1 + 2 hidden dark-mode variants dropped, 9 placeholders
        #expect(p.pixels == 4)
        #expect(p.remote.images == 9)
        #expect(Self.count("class=\"hearth-blocked\"", p.html) == 9)
        #expect(p.remote.fonts == 10)
        #expect(p.html.range(of: "@font-face", options: .caseInsensitive) == nil)
        // the mail's own dark mode is off (it would paint white text on the light card)
        #expect(p.html.range(of: "prefers-color-scheme\\s*:\\s*dark", options: [.regularExpression, .caseInsensitive]) == nil)
        #expect(p.ownColours)
        // the links stay links (tapped, not fetched), the suite's own footer links too
        #expect(p.html.contains("href=\"https://www.amazon.com/gp/r.html?x=1\""))
        #expect(p.html.contains("https://login.mailmasker.org/block/token"))
        // a Content-Security-Policy that allows nothing remote, first in the head
        let csp = p.html.range(of: "Content-Security-Policy")!.lowerBound
        #expect(csp < p.html.range(of: "<style")!.lowerBound)
        #expect(p.html.contains("img-src data: hearth-cid:;"))
        #expect(p.html.contains("font-src data:;"))
    }

    @Test func allowedTheImagesAndFontsComeBackButThePixelsNeverDo() {
        let p = HTMLMail.prepare(Self.amazon, allow: true)
        #expect(!p.blocked)
        #expect(p.html.contains("m.media-amazon.com/images/G/01/token/T2_Shipped_Animated.gif"))
        #expect(p.html.contains("AmazonEmber_Rg"))
        #expect(!p.html.contains("src=\"https://www.amazon.com/gp/r.html"))
        #expect(p.html.contains("img-src * data:"))
    }

    @Test func placeholdersKeepTheDeclaredSize() {
        let hero = HTMLMail.placeholder(#"<img alt="a" src="https://x.example/h.gif" style="border:0;display:block;height:auto;width:100%;" width="584" height="auto">"#)
        #expect(hero.contains("width:100%!important") && hero.contains("aspect-ratio:2/1"), "\(hero)")
        #expect(hero.contains("src=\"\(HTMLMail.blockedSrc)\""))
        #expect(!hero.contains("x.example"))
        let logo = HTMLMail.placeholder(#"<img src="https://x.example/l.png" height="36" style="height:36px;border:0;display:block">"#)
        #expect(logo.contains("width:72px!important") && logo.contains("aspect-ratio:2/1"), "\(logo)")
        let icon = HTMLMail.placeholder(#"<img src="https://x.example/i.png" width="19" height="19" style="width:18px;height:18px;display:block;">"#)
        #expect(icon.contains("width:18px!important") && icon.contains("aspect-ratio:18/18"), "\(icon)")
        #expect(HTMLMail.placeholder(#"<img src="https://x.example/n.png">"#).contains("width:64px!important"))
        #expect(!HTMLMail.placeholder(#"<img src="https://x/a.png" srcset="https://x/a2.png 2x" width="10" height="10">"#).contains("srcset"))
    }

    @Test func remoteStylesImportsFontsSrcsetPostersAndBackgroundsAreHeldBack() {
        let src = """
        <html><head><base href="https://base.example/"><meta http-equiv="refresh" content="0;url=https://r.example"><link rel="stylesheet" href="https://css.example/a.css"><link rel="dns-prefetch" href="//t.example"><link rel="preconnect" href="https://t2.example"><link rel="prefetch" href="https://t3.example/x">
        <style>@import url("https://css.example/b.css"); @import 'https://css.example/c.css'; @font-face{font-family:F;src:url(https://f.example/f.woff2) format('woff2')}
        .bg{background:url(//img.example/bg.png) no-repeat}</style></head><body background="https://img.example/body.png">
        <table><tr><td background="https://img.example/td.png" style="background-image:url('https://img.example/s.png')">x</td></tr></table>
        <picture><source srcset="https://img.example/p.webp"><img src="cid:p1" alt="p"></picture>
        <svg><image href="https://img.example/svg.png"/></svg><input type="image" src="https://img.example/btn.png">
        <video poster="https://img.example/poster.png"><source src="https://v.example/v.mp4"></video>
        <iframe src="https://frame.example/"></iframe><object data="https://obj.example/o"></object>
        <img src="//img.example/proto.png" width="50" height="20"><a href="https://shop.example/?utm_source=x">shop</a></body></html>
        """
        let p = HTMLMail.prepare(src, allow: false)
        #expect(Self.fetchable(p.html).isEmpty, "\(Self.fetchable(p.html))")
        #expect(p.blocked)
        #expect(p.remote.styles >= 3)
        #expect(p.remote.fonts == 1)
        #expect(p.remote.images == 1)
        #expect(p.html.contains("https://shop.example/?utm_source=x"))
        #expect(p.html.contains("hearth-cid:p1"))
        #expect(p.cids == ["p1"])
        let allowed = HTMLMail.prepare(src, allow: true)
        #expect(allowed.html.contains("https://css.example/a.css"))
        #expect(!allowed.html.contains("rel=\"dns-prefetch"))
        #expect(!allowed.html.contains("t2.example"))
        #expect(!allowed.html.contains("t3.example"))
        #expect(!allowed.html.contains("v.example"))   // video never
        #expect(!allowed.html.contains("frame.example"))
        #expect(!allowed.html.contains("obj.example"))
        #expect(!allowed.html.contains("base.example"))
        #expect(!allowed.html.contains("r.example"))
    }

    @Test func aMailWithOnlyATrackingPixelShowsNoBanner() {
        let p = HTMLMail.prepare(#"<p>Hi</p><img src="https://t.example/o.gif" width="1" height="1">"#, allow: false)
        #expect(!p.blocked)
        #expect(p.pixels == 1)
        #expect(p.remote.total == 0)
        #expect(!HTMLMail.prepare("<p>plain</p>", allow: false).blocked)
    }

    @Test func theRuleListAndTheRemoteTest() throws {
        #expect(HTMLMail.isRemote("//x.example/a"))
        #expect(HTMLMail.isRemote(" https://x"))
        #expect(HTMLMail.isRemote("ftp://x/a"))
        #expect(!HTMLMail.isRemote("hearth-cid:a"))
        #expect(!HTMLMail.isRemote("data:image/png;base64,AA"))
        // the content rule list is JSON WebKit takes: two block rules
        let rules = try JSONSerialization.jsonObject(with: Data(HTMLMail.blockRules.utf8)) as? [[String: Any]]
        #expect(rules?.count == 5)
        #expect(((rules?.first?["trigger"] as? [String: Any])?["resource-type"] as? [String])?.contains("document") == false)
        #expect((rules?.first?["action"] as? [String: String])?["type"] == "block")
    }

    @Test func theDarkModeColoursOnlyForAMailWithoutItsOwn() {
        let plain = HTMLMail.prepare("<p>Hello</p>", allow: false, dark: .dark)
        #expect(plain.html.contains("color:#E8E8E8!important"))
        #expect(plain.html.contains("content=\"dark\""))
        let own = HTMLMail.prepare(##"<table bgcolor="#ffffff"><tr><td style="color:#111">Hi</td></tr></table>"##, allow: false, dark: .dark)
        #expect(own.ownColours)
        #expect(!own.html.contains("#E8E8E8"))
        #expect(own.html.contains("html{background:#FFFFFF}"))
        // the mail's light-only rules apply always, its dark-only rules never
        let q = HTMLMail.prepare("<style>@media (prefers-color-scheme: dark){.x{color:white}} @media (prefers-color-scheme: light){.y{color:black}}</style><p class=x>t</p>", allow: false)
        #expect(q.html.contains("hearth-never-dark:1"))
        #expect(q.html.contains("@media (min-width:0px)"))
    }

    @Test func theFourLevelsDecideAsRoundcubes() {
        #expect(!RemoteContent.allowedWithoutContacts(.never, trusted: true))
        #expect(RemoteContent.allowedWithoutContacts(.always, trusted: false))
        #expect(RemoteContent.allowedWithoutContacts(.trusted, trusted: true))
        #expect(!RemoteContent.allowedWithoutContacts(.trusted, trusted: false))
        #expect(RemoteContent.allowedWithoutContacts(.contacts, trusted: true))
        #expect(RemoteContent.asksContacts(.contacts, trusted: false))
        #expect(!RemoteContent.asksContacts(.trusted, trusted: false))
        #expect(RemotePolicy.default == .trusted)
        #expect(RemotePolicy(stored: "bogus") == .trusted)
        #expect(RemotePolicy(stored: nil) == .trusted)
        #expect(ShowAs(stored: nil) == .html)
        #expect(RemoteContent.matches("Ann@Example.com", ["x@y", "ann@example.com "]))
        let card = Contact(uid: "a", name: "Amazon", emails: [ContactValue(value: "Shipment-Tracking@amazon.example")])
        #expect(RemoteContent.isContact("shipment-tracking@amazon.example", in: [card]))
        #expect(!RemoteContent.isContact("other@amazon.example", in: [card]))
    }

    @Test func outsideLinksShowTheirHostAndLoseTheirTracking() {
        let c = LinkCheck.check("https://shop.example/item/1?id=7&utm_source=mail&utm_medium=email&fbclid=abc&gclid=x&mc_eid=9&color=red#top")
        #expect(c.host == "shop.example")
        #expect(c.cleaned == "https://shop.example/item/1?id=7&color=red#top")
        #expect(c.removed == ["utm_source", "utm_medium", "fbclid", "gclid", "mc_eid"])
        #expect(LinkCheck.check("https://a.example/x?utm_campaign=z").cleaned == "https://a.example/x")
        let none = LinkCheck.check("https://www.amazon.com/gp/r.html?x=1")
        #expect(none.host == "www.amazon.com")
        #expect(none.removed.isEmpty)
        #expect(none.original == none.cleaned)
        #expect(!LinkCheck.check("http://plain.example/").secure)
    }

    // MARK: 2 the entire email

    @Test func mailReadCarriesTheHeadersAndTheParts() throws {
        let data = Data(#"""
        {"uid":99,"subject":"Shipped","size":109531,"headers":"From: Amazon.com <a@amazon.example>\nTo: app-ios@mailmasker.dev\nReceived: from x\n\tby y\nSubject: Shipped\n",
         "headers_list":[{"name":"From","value":"Amazon.com <a@amazon.example>"},{"name":"Subject","value":"Shipped"}],
         "parts":[{"id":"1","parent":null,"type":"text/plain","charset":"utf-8","encoding":null,"size":41,"disposition":null,"filename":null,"content_id":null,"inline":true,"role":"text","attachment":null,"alternative":true},
                  {"id":"2","parent":null,"type":"text/html","size":109036,"role":"html","alternative":true,"inline":"1"},
                  {"id":"3.1","parent":"3","type":"application/pdf","size":"12","role":"attachment","attachment":2,"filename":"a.pdf","bogus":{"x":1}}]}
        """#.utf8)
        let m = try JSONCoding.decoder.decode(MailMessage.self, from: data)
        #expect(m.size == 109531)
        #expect(m.rawHeaders?.hasPrefix("From: Amazon.com") == true)
        #expect(m.headersList?.count == 2)
        #expect(m.parts?.map(\.id) == ["1", "2", "3.1"])
        #expect(m.parts?[0].alternative == true)
        #expect(m.parts?[1].inline == true)
        #expect(m.parts?[2].attachment == 2)
        #expect(m.parts?[2].size == 12)
        #expect(m.parts?[2].depth == 1)
        #expect(m.parts?[0].parent == nil)
        // the filter keeps a folded line with its field
        #expect(MailHeaders.filter(m.headers!, "by y") == "Received: from x\n\tby y")
        #expect(MailHeaders.filter(m.headers!, "") == m.headers!)
        // an older suite: no block; the list rebuilt, else the fields mail-read answers
        var old = m; old.headers = nil
        #expect(old.rawHeaders == "From: Amazon.com <a@amazon.example>\nSubject: Shipped")
        old.headersList = nil
        #expect(old.rawHeaders == nil)
        let lines = Dictionary(uniqueKeysWithValues: MailHeaders.lines(old))
        #expect(lines["Subject"] == "Shipped")
        #expect(lines["Size"] == "109531 bytes")
        #expect(lines["Cc"] == nil)
        // and an answer without the new fields still reads
        let older = try JSONCoding.decoder.decode(MailMessage.self, from: Data(#"{"uid":5,"subject":"x"}"#.utf8))
        #expect(older.parts == nil && older.headers == nil)
    }

    @Test func rawAndPartAskTheRightAddresses() async throws {
        let api = HostStub.api("raw100.example") { req, _ in
            if req.url!.path.hasSuffix("/raw") {
                return (200, ["Content-Type": "message/rfc822", "Content-Disposition": "attachment; filename=\"Shipped.eml\"; filename*=UTF-8''Shipped%20%E2%9C%93.eml",
                             "X-Hearth-Sha256": "ABC0"], Data("From: a\r\n\r\nx".utf8))
            }
            return (200, ["Content-Type": "application/octet-stream", "Content-Disposition": "attachment; filename=\"part\""], Data("abc".utf8))
        }
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("raw-\(UUID().uuidString).eml")
        let info = try await api.mailRaw(uid: 99, mailbox: "INBOX", to: dest)
        #expect(info.fileName == "Shipped ✓.eml")
        #expect(info.sha256 == "abc0")
        // the digest the app compares it with: SHA-256 of "abc"
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("abc-\(UUID().uuidString)")
        try Data("abc".utf8).write(to: f)
        #expect(try FileDigest.sha256(f) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(try String(contentsOf: dest, encoding: .utf8).hasPrefix("From: a"))
        let req = HostStub.requests("raw100.example").last!.0
        #expect(req.url!.path == "/api/v1/mail/messages/99/raw")
        #expect(req.url!.query == "mailbox=INBOX")
        _ = try await api.mailPart(uid: 99, mailbox: "INBOX", id: "1.2", to: dest)
        let r2 = HostStub.requests("raw100.example").last!.0
        #expect(r2.url!.path == "/api/v1/mail/messages/99/parts/1.2")
        #expect(r2.url!.query?.contains("download=1") == true)
        #expect(EmlName.of(subject: "Re: a/b", uid: 9) == "Re_ a_b.eml")
        #expect(EmlName.of(subject: "  ", uid: 9) == "message-9.eml")
        #expect(EmlName.of(subject: "x", uid: 9, suite: "Shipped ✓.eml") == "Shipped ✓.eml")
        #expect(AbilityIndex(abilities: [Ability(id: "mail-raw", path: "/api/v1/mail/messages/:uid/raw")]).hasMailRaw)
        #expect(!AbilityIndex().hasMailRaw)
    }
}

#if canImport(WebKit)
import WebKit

/// The rule list compiles in WebKit (an invalid one fails silently in the app: only the CSP would be left).
@MainActor
struct V0100RuleListTests {
    @Test func theBlockRulesCompile() async throws {
        let list: Bool = await withCheckedContinuation { c in
            WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "hearth-test-\(UUID().uuidString)", encodedContentRuleList: HTMLMail.blockRules) { l, e in
                if let e { print("rule list error: \(e)") }
                c.resume(returning: l != nil)
            }
        }
        #expect(list)
    }
}
#endif
