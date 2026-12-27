import Foundation

/// The API's own words: every error is `{"error": "plain words"}` with the status that says what went wrong
/// (`docs/api.md`). The UI shows `message` as it is; `details` keeps the rest of the body.
public struct APIError: LocalizedError, Sendable, Equatable {
    public let status: Int
    public let message: String
    public let details: [String: JSONValue]?

    public init(status: Int, message: String, details: [String: JSONValue]? = nil) {
        self.status = status
        self.message = message
        self.details = details
    }

    public var errorDescription: String? { message }
    public var isNotSignedIn: Bool { status == 401 }
    public var isConflict: Bool { status == 409 }
    public var isNotFound: Bool { status == 404 }
    /// No answer at all (no network, a dropped connection, a timeout): something an outbox may retry.
    public var isOffline: Bool { status == 0 }

    public static func from(status: Int, body: Data?) -> APIError {
        let parsed = parse(body)
        if case .string(let s)? = parsed?["error"], !s.isEmpty {
            return APIError(status: status, message: s, details: parsed)
        }
        return APIError(status: status, message: fallback(status), details: parsed)
    }

    static func fallback(_ status: Int) -> String {
        switch status {
        case 401: return String(localized: "not signed in")
        case 403: return String(localized: "not allowed")
        case 404: return String(localized: "not found")
        case 429: return String(localized: "too many requests: try again in a moment")
        case 502, 503, 504: return String(localized: "the suite did not answer (\(status))")
        default: return String(localized: "the server answered \(status)")
        }
    }

    static func parse(_ body: Data?) -> [String: JSONValue]? {
        guard let body, !body.isEmpty else { return nil }
        return try? JSONDecoder().decode([String: JSONValue].self, from: body)
    }

    /// A transport failure (URLError) in plain words.
    public static func offline(_ error: Error) -> APIError {
        let reason = (error as? URLError)?.localizedDescription ?? error.localizedDescription
        return APIError(status: 0, message: String(localized: "no connection: \(reason)"))
    }
}

/// Any JSON value, for the parts of an answer the app keeps without a model.
public enum JSONValue: Codable, Sendable, Equatable {
    case string(String), number(Double), bool(Bool), object([String: JSONValue]), array([JSONValue]), null

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let s): try c.encode(s)
        case .number(let n): try c.encode(n)
        case .bool(let b): try c.encode(b)
        case .object(let o): try c.encode(o)
        case .array(let a): try c.encode(a)
        case .null: try c.encodeNil()
        }
    }
}

/// A readable line for any failure the UI shows: the API's sentence, or the error's own.
public func userMessage(_ error: Error) -> String {
    if let e = error as? APIError { return e.message }
    if let e = error as? LocalizedError, let d = e.errorDescription { return d }
    if error is URLError { return APIError.offline(error).message }
    return error.localizedDescription
}

/// What to show for a failed call, or nil when the call was only cancelled (a view that reloads or goes away
/// cancels its own task: nothing went wrong, and the newer load answers).
public func shownMessage(_ error: Error) -> String? {
    if error is CancellationError { return nil }
    if let u = error as? URLError, u.code == .cancelled { return nil }
    return userMessage(error)
}
