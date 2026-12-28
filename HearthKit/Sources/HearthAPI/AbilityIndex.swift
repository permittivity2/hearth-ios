import Foundation

/// The live index `GET /api/v1`: what the token's account may use. The app keeps it from sign-in and shows a
/// feature only when the suite lists its abilities -- that is how a Chat tab would appear the day a suite grows one.
public struct AbilityIndex: Codable, Sendable, Hashable {
    public var version: String?
    public var hearthd: String?
    public var abilities: [Ability]

    public init(version: String? = "v1", hearthd: String? = nil, abilities: [Ability] = []) {
        self.version = version; self.hearthd = hearthd; self.abilities = abilities
    }

    public static let empty = AbilityIndex()

    public subscript(id: String) -> Ability? { abilities.first { $0.id == id } }
    public func has(_ id: String) -> Bool { self[id] != nil }
    public func hasAll(_ ids: String...) -> Bool { ids.allSatisfy(has) }
    public var families: Set<String> { Set(abilities.map(\.family).filter { !$0.isEmpty }) }

    public var hasMail: Bool { hasAll("mailboxes", "mail-list", "mail-read") }
    public var hasDrive: Bool { hasAll("drive-list", "drive-download") }
    public var hasNotes: Bool { hasAll("notes-list", "notes-get") }
    public var hasChat: Bool { families.contains("chat") }
    public var hasMailChanges: Bool { has("mail-changes") }
    public var hasDrafts: Bool { hasAll("mail-drafts", "mail-draft-save") }
    public var hasSearch: Bool { has("search") }
    /// The invite box (hearthd 0.113.0).
    public var hasInvites: Bool { hasAll("invites", "invite-send") }
    public var hasChunkedUploads: Bool { hasAll("drive-upload-start", "drive-upload-part", "drive-upload-finish") }
    /// Whether `mail-send` takes attachments: its record lists a `file` parameter.
    public var mailSendTakesFiles: Bool { self["mail-send"]?.takes("file") ?? false }
}

public struct Ability: Codable, Sendable, Hashable {
    public var id: String
    public var title: String?
    public var method: String?
    public var path: String
    public var params: [AbilityParam]?

    public init(id: String, method: String = "GET", path: String, params: [String] = []) {
        self.id = id; self.method = method; self.path = path
        self.params = params.map { AbilityParam(name: $0) }
    }

    /// The first path segment under /api/v1 (mail, drive, notes, chat, ...).
    public var family: String {
        var p = path
        if p.hasPrefix("/api/v1") { p.removeFirst("/api/v1".count) }
        return p.split(separator: "/").first.map(String.init) ?? ""
    }

    public func takes(_ name: String) -> Bool { params?.contains { $0.name == name } ?? false }
}

public struct AbilityParam: Codable, Sendable, Hashable {
    public var name: String
    public var `in`: String?
    public var required: Bool?
    public init(name: String) { self.name = name }
}

/// The single request `drive-upload` takes; bigger files go in parts.
public let singleUploadLimit: Int64 = 64 * 1024 * 1024
