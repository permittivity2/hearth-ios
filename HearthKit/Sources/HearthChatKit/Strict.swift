import Foundation
import HearthAPI

// Chat release 1: the strict setup (four generated words, typed back once) and the reset of the alpha's chat setup.
// Plain Swift like the rest of this target: the words come from the core's generator (the app passes them in), the
// checks of what was typed are the core's (`normalizePasscodeWords`, passed in as a closure), so nothing here decides
// what a word is.

/// The three steps of the strict setup (copy deck 9.1): show the words, type them once, chat is ready. Pure state.
public struct StrictSetup: Sendable, Equatable {
    public enum Step: Sendable, Equatable { case show, type, ready }
    public private(set) var step: Step = .show
    /// The generated words, in order; emptied when the setup ends (they are kept nowhere else by the app).
    public private(set) var words: [String]
    public var typed: String = ""
    public private(set) var error: String?
    /// Whether the words are on screen (one tap shows and hides them).
    public var revealed = true

    public static let mismatch = "Those are not the same words. Look again."

    public init(words: [String]) { self.words = words }

    /// The words as one line, for the screen and the password manager.
    public var line: String { words.joined(separator: " ") }

    /// "I saved them": on to typing.
    public mutating func saved() {
        guard step == .show, !words.isEmpty else { return }
        step = .type; typed = ""; error = nil
    }

    /// Back to the words (the person wants to look again).
    public mutating func lookAgain() {
        guard step == .type else { return }
        step = .show; typed = ""; error = nil
    }

    /// The typed words against the generated ones. `normalize` is the core's `normalizePasscodeWords` (any case, spaces
    /// or hyphens between, a scanned sheet's payload): it may throw for a word that is not on the list, which is no
    /// match either. Never says which word differs.
    public mutating func check(normalize: (String) throws -> String) -> Bool {
        guard step == .type else { return false }
        let want = words.joined(separator: " ")
        if let got = try? normalize(typed), got == want {
            step = .ready; error = nil
            return true
        }
        error = Self.mismatch
        return false
    }

    /// The end: the words and what was typed leave this value.
    public mutating func wipe() { words = []; typed = ""; error = nil; step = .show }
}

/// The epoch of the relay's alpha reset (hearthd 0.147.0): what a device records when it is set up, and when the
/// relay's answer means "chat has been reset".
public enum ResetRule {
    /// A signal from the relay: its current epoch (`reset_epoch` in an answer), or the 409 `chat_reset_required`.
    public enum Signal: Sendable, Equatable {
        case epoch(Int)
        case required(Int?)
    }

    /// `reset_epoch` of a JSON answer (nil when it has none: a realm without the reset, or another kind of answer).
    public static func epoch(inAnswer json: String) -> Int? {
        // a cheap test first: most answers are large lists of ciphertext
        guard json.contains("\"reset_epoch\"") else { return nil }
        let o = RelayJSON.object(json)
        return intValue(o["reset_epoch"])
    }

    /// The signal an error carries: the 409 with `"code": "chat_reset_required"`.
    public static func signal(for error: Error) -> Signal? {
        guard let e = error as? APIError, e.status == 409, case .string(let c)? = e.details?["code"], c == "chat_reset_required" else { return nil }
        if case .number(let n)? = e.details?["reset_epoch"] { return .required(Int(n)) }
        return .required(nil)
    }

    /// Whether a device that recorded `recorded` at its setup must erase its chat and set up again.
    /// - a device with no recorded epoch is in setup (or has nothing): never reset by the relay's words;
    /// - an epoch above the recorded one, or the 409, resets.
    public static func mustReset(recorded: Int?, _ signal: Signal) -> Bool {
        guard let recorded else { return false }
        switch signal {
        case .epoch(let e): return e > recorded
        case .required: return true
        }
    }

    /// The store on this phone is from before the strict setup: a chat store with no recorded epoch.
    public static func isOldAlphaStore(storeExists: Bool, recorded: Int?) -> Bool { storeExists && recorded == nil }

    static func intValue(_ v: Any?) -> Int? {
        if let i = v as? Int { return i }
        if let d = v as? Double { return Int(d) }
        if let s = v as? String { return Int(s) }
        return nil
    }

    /// The body of `chat-device-add`: the label, the kind and (when the relay has an epoch) `setup_epoch`.
    public static func deviceAddBody(label: String, kind: String, setupEpoch: Int?) -> String {
        var o: [String: Any] = ["label": label, "kind": kind]
        if let setupEpoch { o["setup_epoch"] = setupEpoch }
        return RelayJSON.string(o)
    }
}

/// A transport that watches what the relay says about the reset: every answer's `reset_epoch` and the 409
/// `chat_reset_required` go to `onSignal` (the device decides with `ResetRule.mustReset`). The answer is returned, the
/// error rethrown, unchanged.
public struct ResetWatchingTransport: ChatTransport {
    public let inner: any ChatTransport
    public let onSignal: @Sendable (ResetRule.Signal) -> Void
    public init(_ inner: any ChatTransport, onSignal: @escaping @Sendable (ResetRule.Signal) -> Void) {
        self.inner = inner; self.onSignal = onSignal
    }
    public func call(_ method: String, _ path: String, query: [URLQueryItem], body: String?, device: String?, timeout: TimeInterval?) async throws -> String {
        do {
            let a = try await inner.call(method, path, query: query, body: body, device: device, timeout: timeout)
            if let e = ResetRule.epoch(inAnswer: a) { onSignal(.epoch(e)) }
            return a
        } catch {
            if let s = ResetRule.signal(for: error) { onSignal(s) }
            throw error
        }
    }
}

/// The words of the reset screen and the setup (copy deck 9.1 and 9.5).
public enum StrictWords {
    public static let resetBody = "Chat has been reset. Set it up again."
    public static let resetButton = "Set up chat"
    public static let oneTitle = "Your chat key"
    public static let oneBody = "These four words are the only key to your chats. Hearth cannot reset them."
    public static let oneSave = "Save to password manager"
    public static let onePrint = "Print recovery sheet"
    public static let oneNext = "I saved them"
    public static let twoTitle = "Type them once"
    public static let twoBody = "To make sure you have them."
    public static let threeTitle = "Chat is ready"
    public static let lostBody = "Without your four words or another device, your old chats cannot be read. You can start again."
    public static let lostButton = "Start again"
}

/// The epoch to send with `chat-device-add`: the relay's (`GET /devices` answers it), or nil for a realm without the
/// reset (it takes a device without one).
public enum SetupEpoch {
    public static func read(relay: any ChatTransport) async throws -> Int? {
        ResetRule.epoch(inAnswer: try await relay.call("GET", "/devices"))
    }
}
