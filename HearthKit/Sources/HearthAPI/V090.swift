import Foundation

// 0.9.0: the suite's new fields (hearthd 0.124.0) -- a calendar for save-suggestion, one message's suggestions, a name
// already there on upload settled by the suite -- the answer of a move that an Undo needs, and the swipe actions a
// person chooses. No UI here.

/// The answer of mail-move and mail-delete: where the message went and its new UID there (`new_uid`, when the server
/// tells). Read leniently: a move the suite made is never reported as failed because its answer said less.
public struct MailMoveResult: Decodable, Sendable, Hashable {
    public var uid: Int64?
    public var mailbox: String?
    public var to: String?
    public var newUid: Int64?
    /// mail-delete: true when the message was in the Trash and is gone for good.
    public var deleted: Bool
    public init(uid: Int64? = nil, mailbox: String? = nil, to: String? = nil, newUid: Int64? = nil, deleted: Bool = false) {
        self.uid = uid; self.mailbox = mailbox; self.to = to; self.newUid = newUid; self.deleted = deleted
    }

    enum CodingKeys: String, CodingKey { case uid, mailbox, to, newUid, deleted }

    public init(from decoder: Decoder) throws {
        guard let c = try? decoder.container(keyedBy: CodingKeys.self) else { self.init(); return }
        func int(_ k: CodingKeys) -> Int64? {
            if let i = try? c.decodeIfPresent(Int64.self, forKey: k) { return i }
            if let s = try? c.decodeIfPresent(String.self, forKey: k) { return Int64(s) }
            return nil
        }
        self.init(uid: int(.uid), mailbox: try? c.decodeIfPresent(String.self, forKey: .mailbox),
                  to: try? c.decodeIfPresent(String.self, forKey: .to), newUid: int(.newUid),
                  deleted: (try? c.decodeIfPresent(LooseBool.self, forKey: .deleted))?.wrappedValue ?? false)
    }
}

public struct UploadFinishRequest: Codable, Sendable { public var onConflict: String }

extension AbilityIndex {
    /// save-suggestion takes `calendar` (a slug): the event editor's calendar picker shows for a suggestion too.
    public var saveSuggestionTakesCalendar: Bool { self["save-suggestion"]?.takes("calendar") ?? false }
    /// calendar-suggestions answers one message's (`message_id`, or `uid` + `mailbox`) instead of the whole list.
    public var suggestionsByMessage: Bool {
        guard let a = self["calendar-suggestions"] else { return false }
        return a.takes("message_id") || (a.takes("uid") && a.takes("mailbox"))
    }
    /// drive-upload takes `on_conflict` (rename: the suite gives the next free name; no race with another upload).
    public var uploadTakesOnConflict: Bool { self["drive-upload"]?.takes("on_conflict") ?? false }
    /// The upload in parts settles the name at its finish (`on_conflict` on drive-upload-finish or -start).
    public var chunkedUploadTakesOnConflict: Bool {
        (self["drive-upload-finish"]?.takes("on_conflict") ?? false) || (self["drive-upload-start"]?.takes("on_conflict") ?? false)
    }
}

extension SuiteAPI {
    /// calendar-suggestions for one message: by its Message-ID when it has one, else by its folder and UID.
    public func calendarSuggestions(messageId: String?, uid: Int64?, mailbox: String?) async throws -> [CalSuggestion] {
        var q: [URLQueryItem] = []
        if let id = messageId?.trimmingCharacters(in: .whitespaces), !id.isEmpty {
            q.append(URLQueryItem(name: "message_id", value: id))
        } else if let uid, let mailbox {
            q += [URLQueryItem(name: "uid", value: String(uid)), URLQueryItem(name: "mailbox", value: mailbox)]
        }
        return try await client.get("/api/v1/calendar/suggestions", query: q, as: CalSuggestionList.self).items
    }
}

/// What a swipe on a message does (Settings > Mail > Swipe actions; the same choice as Hearth for Android 0.12.0).
public enum SwipeAction: String, Sendable, CaseIterable, Identifiable, Codable {
    case archive, trash, readUnread = "read", flag, none
    public var id: String { rawValue }

    /// Swipe right (from the leading edge) and swipe left, as a new install has them.
    public static let defaultRight: SwipeAction = .archive
    public static let defaultLeft: SwipeAction = .trash
    public static let rightKey = "swipeRight"
    public static let leftKey = "swipeLeft"

    public init(stored: String?, fallback: SwipeAction) { self = stored.flatMap(SwipeAction.init(rawValue:)) ?? fallback }

    /// The choice's name in Settings.
    public var title: String {
        switch self {
        case .archive: return String(localized: "Archive")
        case .trash: return String(localized: "Trash")
        case .readUnread: return String(localized: "Read / unread")
        case .flag: return String(localized: "Flag")
        case .none: return String(localized: "Nothing")
        }
    }

    /// Whether the swipe shows anything for this message in this folder (no Archive inside the archive folder).
    public func applies(inArchive: Bool) -> Bool {
        switch self {
        case .none: return false
        case .archive: return !inArchive
        default: return true
        }
    }
}

/// The words of the bar after a move ("Archived", "Moved to Trash") and of an Undo.
public enum MoveWords {
    public static func done(archive: Bool, count: Int, to: String) -> String {
        if archive { return count == 1 ? String(localized: "Archived") : String(localized: "\(count) archived") }
        return count == 1 ? String(localized: "Moved to \(to)") : String(localized: "\(count) moved to \(to)")
    }
}
