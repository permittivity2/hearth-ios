import Foundation
import HearthAPI

/// `-HearthDemoSuite -HearthDemo0100`: 0.10.0 on the made-up suite -- "Your order has shipped" (uid 98) is the scrubbed
/// Amazon shipping mail (13 images with 2 tracking pixels, 10 remote fonts, CSS url()s, its own dark-mode CSS, tracking
/// links) with hearthd 0.126.0's `headers`, `headers_list` and `parts`, mail-raw (its .eml), mail-part, mail-headers;
/// its sender is a contact (contacts-list `q=`), Sender 2 is not; mail-send refuses a multipart send without the .eml
/// when the app forwards as attachment. Never used otherwise.
extension DemoSuiteProtocol {
    nonisolated(unsafe) static var v0100 = false
    static let amazonUid: Int64 = 98
    static let amazonSender = "shipment-tracking@amazon.example"

    static func demoFile(_ name: String, _ ext: String) -> Data {
        guard let u = Bundle.main.url(forResource: name, withExtension: ext) else { return Data() }
        return (try? Data(contentsOf: u)) ?? Data()
    }

    /// The fixture's HTML with a newsletter link carrying tracking parameters (the link check's test).
    static let amazonHTML: String = String(decoding: demoFile("amazon-shipped", "html"), as: UTF8.self)
        .replacingOccurrences(of: "</body>", with: #"<p style="text-align:center"><a href="https://shop.example/item/7?color=red&utm_source=mail&utm_medium=email&fbclid=abc&gclid=x&mc_eid=9">Track your package</a></p></body>"#)

    /// The .eml as stored (CRLF line ends), To: the demo account.
    static let amazonEml: Data = {
        let s = String(decoding: demoFile("amazon-shipped", "eml"), as: UTF8.self)
            .replacingOccurrences(of: "To: app-m1@mailmasker.dev", with: "To: annabelle.longname@example.net")
            .replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r\n")
        return Data(s.utf8)
    }()

    static var amazonHeaderBlock: String {
        let s = String(decoding: amazonEml, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n")
        return String(s[..<(s.range(of: "\n\n")?.lowerBound ?? s.endIndex)]) + "\n"
    }

    static var amazonMessage: [String: Any] {
        let block = amazonHeaderBlock
        let list: [[String: String]] = block.split(separator: "\n").compactMap { l in
            guard let c = l.firstIndex(of: ":") else { return nil }
            return ["name": String(l[..<c]), "value": l[l.index(after: c)...].trimmingCharacters(in: .whitespaces)]
        }
        return [
            "uid": amazonUid, "mailbox": "INBOX", "from": "Amazon.com <\(amazonSender)>", "from_address": amazonSender,
            "to": "annabelle.longname@example.net", "subject": "Your order has shipped", "date": "2026-12-25T09:00:00Z",
            "message_id": "<demo-98@amazon.example>", "size": amazonEml.count,
            "text": "Lorem ipsum dolor sit amet (test copy).\nTrack your package: https://shop.example/item/7?color=red&utm_source=mail",
            "html": amazonHTML, "html_truncated": false, "attachments": [],
            "headers": block, "headers_list": list,
            "parts": [
                ["id": "1", "parent": NSNull(), "type": "text/plain", "charset": "utf-8", "encoding": NSNull(), "size": 41, "disposition": NSNull(),
                 "filename": NSNull(), "content_id": NSNull(), "inline": true, "role": "text", "attachment": NSNull(), "alternative": true],
                ["id": "2", "parent": NSNull(), "type": "text/html", "charset": "utf-8", "encoding": "8bit", "size": amazonHTML.utf8.count, "disposition": NSNull(),
                 "filename": NSNull(), "content_id": NSNull(), "inline": true, "role": "html", "attachment": NSNull(), "alternative": true],
            ],
        ]
    }

    static func route0100(_ method: String, _ path: String, _ q: [String: String], _ body: Data) -> (Int, Any)? {
        guard v0100 else { return nil }
        let base = "/api/v1/mail/messages/\(amazonUid)"
        switch (method, path) {
        case ("GET", base): return (200, amazonMessage)
        case ("GET", base + "/raw"): return (200, Bytes(data: amazonEml, type: "message/rfc822"))
        case ("GET", base + "/headers"): return (200, ["uid": amazonUid, "mailbox": "INBOX", "headers": amazonHeaderBlock])
        case ("GET", base + "/parts/1"): return (200, Bytes(data: Data("Lorem ipsum dolor sit amet (test copy).\n".utf8), type: "text/plain"))
        case ("GET", base + "/parts/2"): return (200, Bytes(data: Data(amazonHTML.utf8), type: "text/html"))
        case ("GET", "/api/v1/contacts"):
            let want = (q["q"] ?? "").lowercased()
            let items: [[String: Any]] = want == amazonSender
                ? [["uid": "amazon", "name": "Amazon", "email": amazonSender, "emails": [["value": amazonSender, "type": "work"]]]] : []
            return (200, ["items": items, "total": items.count, "offset": 0, "limit": 25, "next": NSNull()])
        case ("POST", "/api/v1/mail/send"):
            let text = String(decoding: body, as: UTF8.self)
            // a multipart send: Forward as attachment must carry the .eml as message/rfc822
            guard text.contains("Content-Disposition: form-data") else { return nil }
            guard text.contains("Content-Type: message/rfc822"), text.contains(".eml\""), text.contains("Message-ID: <ios0100") || text.contains("shipment-tracking@amazon.example") else {
                return err(400, "demo: the forwarded message was not attached as an .eml")
            }
            return (202, ["message_id": "<demo-fwd@example.net>", "from": "annabelle.longname@example.net", "queued": "queued as DEMO"])
        default:
            return nil
        }
    }

    /// The abilities 0.10.0 adds to the demo suite's index (with `-HearthDemo0100`).
    static let abilities0100: [Ability] = [
        Ability(id: "mail-raw", path: "/api/v1/mail/messages/:uid/raw", params: ["uid", "mailbox", "format"]),
        Ability(id: "mail-part", path: "/api/v1/mail/messages/:uid/parts/:id", params: ["uid", "id", "mailbox", "charset", "download"]),
        Ability(id: "mail-headers", path: "/api/v1/mail/messages/:uid/headers", params: ["uid", "mailbox"]),
        Ability(id: "mail-send", method: "POST", path: "/api/v1/mail/send",
                params: ["to", "cc", "bcc", "subject", "text", "from", "in_reply_to", "file", "drive_id", "draft_uid", "from_chosen"]),
    ]
}
