import Foundation
import CryptoKit

/// The abilities the app uses, one function each (`docs/api.md`; the ids in the comments are the index's).
public struct SuiteAPI: Sendable {
    public let client: HearthClient
    public init(client: HearthClient) { self.client = client }
    public var suite: Suite { client.suite }

    // MARK: the index and the account
    public func index() async throws -> AbilityIndex { try await client.get("/api/v1") }
    public func account() async throws -> Account { try await client.get("/api/v1/account") }

    // MARK: invites (docs/invites.md)
    public func invites() async throws -> InviteStatus { try await client.get("/api/v1/invites") }

    /// invite-send: 201 with the count left; a refusal is the API's sentence (403 not now, 400 not an address or one
    /// of the suite, 409 someone invited them already).
    public func inviteSend(address: String) async throws -> InviteSendResult {
        try await client.send("POST", "/api/v1/invites", body: InviteSendRequest(address: address.trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    public func inviteRevoke(id: Int64) async throws {
        let _: JSONValue = try await client.send("DELETE", "/api/v1/invites/\(id)")
    }

    // MARK: mail
    /// mail-identities: the addresses the account may write from (hearthd 0.117.0).
    public func mailIdentities() async throws -> MailIdentities { try await client.get("/api/v1/mail/identities") }

    public func mailboxes() async throws -> [Mailbox] { try await client.get("/api/v1/mail/mailboxes", as: MailboxList.self).items }

    /// mail-list: the headers of a folder, newest first, `before` the `next` of the previous page; `q` the server's search.
    public func mailList(mailbox: String, limit: Int = 50, before: Int64? = nil, q: String? = nil) async throws -> MailPage {
        var query = [URLQueryItem(name: "mailbox", value: mailbox), URLQueryItem(name: "limit", value: String(limit))]
        if let before { query.append(URLQueryItem(name: "before", value: String(before))) }
        if let q, !q.isEmpty { query.append(URLQueryItem(name: "q", value: q)) }
        return try await client.get("/api/v1/mail/messages", query: query)
    }

    /// mail-read; `markSeen` marks it read in the same call.
    public func mailRead(uid: Int64, mailbox: String, markSeen: Bool = false) async throws -> MailMessage {
        var query = [URLQueryItem(name: "mailbox", value: mailbox)]
        if markSeen { query.append(URLQueryItem(name: "seen", value: "1")) }
        return try await client.get("/api/v1/mail/messages/\(uid)", query: query)
    }

    public func mailSend(_ request: SendMailRequest) async throws -> SendMailResult {
        try await client.send("POST", "/api/v1/mail/send", body: request)
    }

    /// mail-send as multipart: the fields, one `file` part per attachment, one `drive_id` per drive file.
    public func mailSend(_ request: SendMailRequest, files: [(name: String, mimeType: String, url: URL)], driveIds: [Int64] = []) async throws -> SendMailResult {
        if files.isEmpty && driveIds.isEmpty { return try await mailSend(request) }
        var form = MultipartForm()
        request.to.forEach { form.add("to", $0) }
        request.cc.forEach { form.add("cc", $0) }
        request.bcc.forEach { form.add("bcc", $0) }
        form.add("subject", request.subject)
        form.add("text", request.text)
        if let from = request.from { form.add("from", from) }
        if let r = request.inReplyTo { form.add("in_reply_to", r) }
        if let c = request.fromChosen { form.add("from_chosen", c ? "true" : "false") }
        driveIds.forEach { form.add("drive_id", String($0)) }
        for f in files { form.addFile("file", fileName: f.name, mimeType: f.mimeType, url: f.url) }
        return try await client.sendMultipart("/api/v1/mail/send", form: form)
    }

    /// mail-send of a saved draft as it is (the draft is deleted by the suite).
    public func mailSendDraft(uid: Int64) async throws -> SendMailResult {
        struct Body: Encodable { let draftUid: Int64 }
        return try await client.send("POST", "/api/v1/mail/send", body: Body(draftUid: uid))
    }

    public func drafts(limit: Int = 50) async throws -> MailPage {
        try await client.get("/api/v1/mail/drafts", query: [URLQueryItem(name: "limit", value: String(limit))])
    }

    public func draftSave(_ request: DraftSaveRequest) async throws -> DraftSaveResult {
        try await client.send("POST", "/api/v1/mail/drafts", body: request)
    }

    public func draftDelete(uid: Int64) async throws {
        let _: JSONValue = try await client.send("DELETE", "/api/v1/mail/drafts/\(uid)")
    }

    /// mail-move: the folder is made when missing; the answer says the message's new UID there when the server tells
    /// (`new_uid`: what an Undo moves back).
    @discardableResult
    public func mailMove(uid: Int64, mailbox: String, to: String) async throws -> MailMoveResult {
        try await client.send("POST", "/api/v1/mail/messages/\(uid)/move", body: MoveMailRequest(mailbox: mailbox, to: to))
    }

    public func mailFlag(uid: Int64, mailbox: String, seen: Bool? = nil, flagged: Bool? = nil) async throws {
        let _: JSONValue = try await client.send("POST", "/api/v1/mail/messages/\(uid)/flags", body: FlagMailRequest(mailbox: mailbox, seen: seen, flagged: flagged))
    }

    /// mail-delete: to the Trash (from the Trash, gone).
    @discardableResult
    public func mailDelete(uid: Int64, mailbox: String) async throws -> MailMoveResult {
        try await client.send("DELETE", "/api/v1/mail/messages/\(uid)", query: [URLQueryItem(name: "mailbox", value: mailbox)])
    }

    /// mail-changes: one call for a poll; the cursor is the API's own, kept and sent back.
    public func mailChanges(since cursor: String?, mailboxes: [String]? = nil) async throws -> MailChanges {
        var query: [URLQueryItem] = []
        if let cursor { query.append(URLQueryItem(name: "since", value: cursor)) }
        if let mailboxes, !mailboxes.isEmpty { query.append(URLQueryItem(name: "mailboxes", value: mailboxes.joined(separator: ","))) }
        return try await client.get("/api/v1/mail/changes", query: query)
    }

    public func downloadAttachment(uid: Int64, index: Int, mailbox: String, to destination: URL) async throws -> DownloadInfo {
        try await client.download("/api/v1/mail/messages/\(uid)/attachments/\(index)", query: [URLQueryItem(name: "mailbox", value: mailbox)], to: destination)
    }

    // MARK: search
    /// search; `ai` is Ask (the AI answers from what the search finds; 409 with the notice before the agreement).
    public func search(_ q: String, in sources: [String]? = nil, ai: Bool = false) async throws -> SearchAnswer {
        var query = [URLQueryItem(name: "q", value: q)]
        if let sources { query.append(URLQueryItem(name: "in", value: sources.joined(separator: ","))) }
        if ai { query.append(URLQueryItem(name: "ai", value: "1")) }
        var r = client.request("GET", "/api/v1/search", query: query)
        if ai { r.timeoutInterval = 120 }
        let (data, _) = try await client.perform(r)
        return try client.decode(SearchAnswer.self, data)
    }

    // MARK: drive (by id; the top folder has none)
    public func driveList(id: Int64?) async throws -> DriveListing {
        try await client.get("/api/v1/drive/list", query: id.map { [URLQueryItem(name: "id", value: String($0))] } ?? [])
    }

    public func driveMkdir(parent: Int64?, name: String) async throws -> DriveResult {
        try await client.send("POST", "/api/v1/drive/mkdir", body: DriveMkdirRequest(id: parent, name: name))
    }

    public func driveRename(id: Int64, name: String) async throws -> DriveResult {
        try await client.send("POST", "/api/v1/drive/rename", body: DriveRenameRequest(id: id, name: name))
    }

    public func driveDelete(id: Int64) async throws -> DriveResult {
        try await client.send("DELETE", "/api/v1/drive/item", query: [URLQueryItem(name: "id", value: String(id))])
    }

    public func driveShare(id: Int64, expiresDays: Int = 7) async throws -> DriveResult {
        try await client.send("POST", "/api/v1/drive/shares", body: DriveShareRequest(id: id, expiresDays: expiresDays))
    }

    public func driveDownload(id: Int64, to destination: URL) async throws -> DownloadInfo {
        try await client.download("/api/v1/drive/file", query: [URLQueryItem(name: "id", value: String(id))], to: destination)
    }

    /// drive-upload: one request (up to 64 MB) into the folder `parent` (nil: the top folder).
    /// `onConflict` (hearthd 0.124.0: replace, rename, fail) only for a suite whose drive-upload lists it.
    public func driveUpload(parent: Int64?, name: String, mimeType: String, file: URL, onConflict: String? = nil) async throws -> DriveUploadResult {
        var form = MultipartForm()
        if let parent { form.add("id", String(parent)) } else { form.add("dir", "") }
        if let onConflict { form.add("on_conflict", onConflict) }
        form.addFile("file", fileName: name, mimeType: mimeType, url: file)
        return try await client.sendMultipart("/api/v1/drive/upload", form: form)
    }

    public func uploadStart(_ request: UploadStartRequest) async throws -> UploadStartResult {
        try await client.send("POST", "/api/v1/drive/uploads", body: request)
    }

    public func uploadPart(uploadId: String, n: Int, data: Data) async throws {
        var r = client.request("PUT", "/api/v1/drive/uploads/\(uploadId)/\(n)")
        r.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        r.httpBody = data
        r.timeoutInterval = 600
        _ = try await client.perform(r)
    }

    public func uploadStatus(uploadId: String) async throws -> UploadStatus {
        try await client.get("/api/v1/drive/uploads/\(uploadId)")
    }

    /// The finish answers the file's row with `requested_name` and `renamed` (hearthd 0.124.0); `onConflict` is
    /// decided here (a `fail` keeps the parts for another finish).
    public func uploadFinish(uploadId: String, onConflict: String? = nil) async throws -> DriveItem {
        if let onConflict { return try await client.send("POST", "/api/v1/drive/uploads/\(uploadId)/finish", body: UploadFinishRequest(onConflict: onConflict)) }
        return try await client.send("POST", "/api/v1/drive/uploads/\(uploadId)/finish")
    }

    public func uploadCancel(uploadId: String) async throws {
        let _: JSONValue = try await client.send("DELETE", "/api/v1/drive/uploads/\(uploadId)")
    }

    // MARK: notes
    public func notesList(q: String? = nil) async throws -> [Note] {
        try await client.get("/api/v1/notes", query: q.flatMap { $0.isEmpty ? nil : [URLQueryItem(name: "q", value: $0)] } ?? [], as: NotesList.self).notes
    }
    public func noteGet(id: Int64) async throws -> Note { try await client.get("/api/v1/notes/\(id)") }
    public func noteCreate(title: String, body: String) async throws -> Note {
        try await client.send("POST", "/api/v1/notes", body: NoteCreateRequest(title: title, body: body))
    }
    /// notes-update with the revision read; a stale one is the API's 409 sentence.
    public func noteUpdate(id: Int64, revision: Int64, title: String, body: String) async throws -> Note {
        try await client.send("PUT", "/api/v1/notes/\(id)", body: NoteUpdateRequest(revision: revision, title: title, body: body))
    }
    public func noteDelete(id: Int64) async throws {
        let _: JSONValue = try await client.send("DELETE", "/api/v1/notes/\(id)")
    }
}

/// A file over `singleUploadLimit` goes up in parts: start (with its sha256), each part, finish; a part already
/// received (after a dropped connection, `drive-upload-status`) is not sent again.
public struct ChunkedUploader: Sendable {
    public let api: SuiteAPI
    public init(api: SuiteAPI) { self.api = api }

    public static func sha256(of file: URL) throws -> String {
        let h = try FileHandle(forReadingFrom: file)
        defer { try? h.close() }
        var hasher = SHA256()
        while let chunk = try h.read(upToCount: 4 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// How a file of `size` splits into parts of `partSize`: (part number from 1, offset, length).
    public static func plan(size: Int64, partSize: Int64) -> [(n: Int, offset: Int64, length: Int64)] {
        guard size > 0, partSize > 0 else { return [] }
        var out: [(Int, Int64, Int64)] = []
        var offset: Int64 = 0
        var n = 1
        while offset < size {
            let len = min(partSize, size - offset)
            out.append((n, offset, len))
            offset += len
            n += 1
        }
        return out
    }

    public func upload(file: URL, name: String, parent: Int64?, onConflict: String? = nil, progress: (@Sendable (Double) -> Void)? = nil) async throws -> DriveItem {
        let size = Int64((try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0)
        let sha = try Self.sha256(of: file)
        let start = try await api.uploadStart(UploadStartRequest(parentId: parent, name: name, size: size, sha256: sha, onConflict: onConflict))
        let partSize = start.partSize ?? 32 * 1024 * 1024
        let parts = Self.plan(size: size, partSize: partSize)
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        do {
            for (i, p) in parts.enumerated() {
                try Task.checkCancellation()
                try handle.seek(toOffset: UInt64(p.offset))
                let data = try handle.read(upToCount: Int(p.length)) ?? Data()
                var tries = 0
                while true {
                    do { try await api.uploadPart(uploadId: start.uploadId, n: p.n, data: data); break }
                    catch let e as APIError where e.isOffline && tries < 2 { tries += 1 }
                }
                progress?(Double(i + 1) / Double(max(parts.count, 1)))
            }
            return try await api.uploadFinish(uploadId: start.uploadId, onConflict: onConflict)
        } catch is CancellationError {
            try? await api.uploadCancel(uploadId: start.uploadId)
            throw CancellationError()
        }
    }
}
