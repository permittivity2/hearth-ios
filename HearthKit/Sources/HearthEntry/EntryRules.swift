import Foundation
import CommonCrypto

// The Entry Code's pure rules (hearth-android's `EntryLogic.kt`, the same numbers and words): what a code is, how it is
// hashed and checked, how long a wrong try waits, how the entry timeout is typed. No UI and no Keychain here: the
// tests drive all of it. The code is a gate on the phone app, not encryption.

/// The kinds of code: typed characters, or pictures picked in order from a grid of 24. Stored by `rawValue`.
public enum EntryKind: String, CaseIterable, Sendable, Identifiable {
    case text, animals, cars, foods
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .text: "Characters"
        case .animals: "Animals"
        case .cars: "Cars and things that go"
        case .foods: "Foods"
        }
    }
    public var pictures: Bool { self != .text }
}

/// The three grids, 24 pictures each. A pick is stored by its stable NAME (`tiger`, `fire-truck`, `pizza`), never a glyph:
/// the phone's emoji art differs from one iOS to the next, the name does not. Animals are the chat grid's drawings (the
/// same 24 names, in the core's order -- a test keeps the two lists equal); cars and foods are emoji the phone draws.
public enum EntryPictures {
    public static let animals: [String] = [
        "dog", "cat", "gerbil", "hamster", "monkey", "elephant", "giraffe", "penguin", "badger", "lion", "water-buffalo", "snake",
        "butterfly", "ant", "grasshopper", "scorpion", "raccoon", "marmot", "turkey", "black-bear", "camel-spider", "octopus", "owl", "frog",
    ]
    public static let cars: [(name: String, glyph: String)] = [
        ("car", "\u{1F697}"), ("taxi", "\u{1F695}"), ("suv", "\u{1F699}"), ("bus", "\u{1F68C}"), ("race-car", "\u{1F3CE}\u{FE0F}"),
        ("police-car", "\u{1F693}"), ("ambulance", "\u{1F691}"), ("fire-truck", "\u{1F692}"), ("delivery-truck", "\u{1F69A}"),
        ("tractor", "\u{1F69C}"), ("scooter", "\u{1F6F5}"), ("motorcycle", "\u{1F3CD}\u{FE0F}"), ("bicycle", "\u{1F6B2}"),
        ("kick-scooter", "\u{1F6F4}"), ("skateboard", "\u{1F6F9}"), ("train", "\u{1F682}"), ("tram", "\u{1F68A}"),
        ("airplane", "\u{2708}\u{FE0F}"), ("helicopter", "\u{1F681}"), ("rocket", "\u{1F680}"), ("sailboat", "\u{26F5}"),
        ("ship", "\u{1F6A2}"), ("canoe", "\u{1F6F6}"), ("speedboat", "\u{1F6A4}"),
    ]
    public static let foods: [(name: String, glyph: String)] = [
        ("pizza", "\u{1F355}"), ("hamburger", "\u{1F354}"), ("fries", "\u{1F35F}"), ("hot-dog", "\u{1F32D}"), ("taco", "\u{1F32E}"),
        ("sushi", "\u{1F363}"), ("cake", "\u{1F370}"), ("ice-cream", "\u{1F366}"), ("doughnut", "\u{1F369}"), ("cookie", "\u{1F36A}"),
        ("popcorn", "\u{1F37F}"), ("apple", "\u{1F34E}"), ("banana", "\u{1F34C}"), ("grapes", "\u{1F347}"), ("strawberry", "\u{1F353}"),
        ("watermelon", "\u{1F349}"), ("pineapple", "\u{1F34D}"), ("cherries", "\u{1F352}"), ("carrot", "\u{1F955}"), ("corn", "\u{1F33D}"),
        ("broccoli", "\u{1F966}"), ("bread", "\u{1F35E}"), ("cheese", "\u{1F9C0}"), ("pretzel", "\u{1F968}"),
    ]

    public static func names(_ kind: EntryKind) -> [String] {
        switch kind {
        case .animals: animals
        case .cars: cars.map(\.name)
        case .foods: foods.map(\.name)
        case .text: []
        }
    }

    /// The glyph of a car or a food; nil for an animal (drawn by the app) or an unknown name.
    public static func glyph(_ kind: EntryKind, _ name: String) -> String? {
        switch kind {
        case .cars: cars.first { $0.name == name }?.glyph
        case .foods: foods.first { $0.name == name }?.glyph
        default: nil
        }
    }

    /// "fire-truck" -> "Fire truck": what VoiceOver says and the "Show my picks" line shows.
    public static func label(_ name: String) -> String {
        let s = name.replacingOccurrences(of: "-", with: " ")
        return s.prefix(1).uppercased() + s.dropFirst()
    }
}

public enum EntryRules {
    public static let min = 4
    public static let maxText = 32
    public static let maxPictures = 10

    /// What to fix, in plain words, or nil when the code is fine. `picks` are stable picture names for a picture kind.
    public static func problem(kind: EntryKind, text: String, picks: [String]) -> String? {
        if kind.pictures {
            let names = Set(EntryPictures.names(kind))
            if picks.count < min { return "Pick at least \(min) pictures." }
            if picks.count > maxPictures { return "Pick at most \(maxPictures) pictures." }
            if picks.contains(where: { !names.contains($0) }) { return "Pick pictures from the grid." }
            return nil
        }
        let n = normalise(text).unicodeScalars.count
        if n < min { return "A code has at least \(min) characters." }
        if n > maxText { return "A code has at most \(maxText) characters." }
        return nil
    }

    public static func normalise(_ text: String) -> String { text.precomposedStringWithCanonicalMapping }

    /// What is hashed: the kind first, so a typed `a,b,c,d` is never the same as four picks.
    public static func secret(kind: EntryKind, text: String, picks: [String]) -> String {
        kind.pictures ? kind.rawValue + ":" + picks.joined(separator: ",") : "text:" + normalise(text)
    }
}

/// A stored hash: PBKDF2-HMAC-SHA256, a random salt. Cheap on purpose (it is a gate); the wrong-code wait does the rest.
public struct EntryHash: Codable, Sendable, Equatable {
    public var salt: Data
    public var iterations: Int
    public var hash: Data
    public func matches(_ secret: String) -> Bool {
        guard let d = EntryHashing.derive(secret, salt: salt, iterations: iterations) else { return false }
        return EntryHashing.constantTimeEqual(d, hash)
    }
}

public enum EntryHashing {
    public static let iterations = 60_000

    public static func derive(_ secret: String, salt: Data, iterations: Int) -> Data? {
        var out = Data(count: 32)
        let pw = Data(secret.utf8)
        let status: Int32 = out.withUnsafeMutableBytes { o in
            salt.withUnsafeBytes { s in
                pw.withUnsafeBytes { p in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                                         p.baseAddress?.assumingMemoryBound(to: CChar.self), pw.count,
                                         s.baseAddress?.assumingMemoryBound(to: UInt8.self), salt.count,
                                         CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(iterations),
                                         o.baseAddress?.assumingMemoryBound(to: UInt8.self), 32)
                }
            }
        }
        return status == Int32(kCCSuccess) ? out : nil
    }

    public static func create(_ secret: String, iterations: Int = EntryHashing.iterations) -> EntryHash? {
        var salt = Data(count: 16)
        let r = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
        guard r == errSecSuccess, let h = derive(secret, salt: salt, iterations: iterations) else { return nil }
        return EntryHash(salt: salt, iterations: iterations, hash: h)
    }

    public static func constantTimeEqual(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        var d: UInt8 = 0
        for (x, y) in zip(a, b) { d |= x ^ y }
        return d == 0
    }
}

/// What wrong tries cost. Two are free; the third in a row waits 10 minutes; each wrong try after that waits longer:
/// 1 hour, 12 hours, 1 day, 1 week, 1 month, 1 year, 10 years, 100 years. A right code starts the count again.
public enum WrongCodeWait {
    private static let minute: Int64 = 60_000
    private static let hour = 60 * minute
    private static let day = 24 * hour
    /// The wait after the 3rd, 4th, ... wrong try in a row. The last entry stands for every try after it.
    public static let schedule: [Int64] = [10 * minute, hour, 12 * hour, day, 7 * day, 30 * day, 365 * day, 3650 * day, 36500 * day]
    public static let freeTries = 2

    /// Milliseconds to wait once `failures` wrong tries in a row have happened (0 for the first two).
    public static func after(_ failures: Int) -> Int64 {
        failures <= freeTries ? 0 : schedule[Swift.min(failures - freeTries, schedule.count) - 1]
    }

    /// How long is still to wait. The time waited is the LARGER of the wall clock's and the monotonic clock's, so a wall
    /// clock set back cannot shorten a wait; the monotonic clock starts over at a restart (`sameBoot` false): then only
    /// the wall clock counts.
    public static func remaining(waitMs: Int64, startWall: Int64, startMono: Int64, sameBoot: Bool, nowWall: Int64, nowMono: Int64) -> Int64 {
        guard waitMs > 0 else { return 0 }
        let byWall = nowWall - startWall
        let byMono = sameBoot ? nowMono - startMono : 0
        return Swift.max(waitMs - Swift.max(byWall, byMono, 0), 0)
    }

    /// "9 min 40 s", "1 h 5 min", "3 days 2 h", "10 years": the countdown line.
    public static func say(_ ms: Int64) -> String {
        let total = (ms + 999) / 1000
        if total <= 0 { return "a moment" }
        let d = total / 86_400, h = total % 86_400 / 3600, m = total % 3600 / 60, s = total % 60
        if d >= 365 * 2 { return "\(d / 365) years" }
        if d >= 365 { return "1 year" }
        if d >= 60 { return "\(d / 30) months" }
        if d >= 1 { return "\(d) day\(d == 1 ? "" : "s")" + (h > 0 && d < 7 ? " \(h) h" : "") }
        if h >= 1 { return "\(h) h" + (m > 0 ? " \(m) min" : "") }
        if m >= 1 { return "\(m) min" + (s > 0 && m < 10 ? " \(s) s" : "") }
        return "\(s) s"
    }
}

/// The entry timeout as a person types it: plain minutes (`90`) or units `w d h m` combined (`2d4h5m`), any case.
public enum EntryTimeout {
    public static let defaultMinutes = 15
    public static let maxMinutes = 40_320          // 28 days
    /// The quick buttons.
    public static let presets: [(label: String, minutes: Int)] = [("1 minute", 1), ("15 minutes", 15), ("1 hour", 60), ("1 day", 1440), ("1 week", 10_080)]
    static let badShape = "Use minutes (90) or units w, d, h, m (2d4h5m)."

    public enum Parsed: Equatable, Sendable {
        case ok(Int)
        case bad(String)
    }

    public static func parse(_ input: String, maxMinutes: Int = EntryTimeout.maxMinutes) -> Parsed {
        let t = input.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: " ", with: "")
        let tooLong = Parsed.bad("That is too long. The most is \(say(maxMinutes)).")
        if t.isEmpty { return .bad("Type how long, for example 90, 2h30m or 1d.") }
        var minutes = 0
        if t.allSatisfy({ $0.isASCII && $0.isNumber }) {
            guard let n = Int(t) else { return tooLong }
            minutes = n
        } else {
            var seen = Set<Character>()
            var number = ""
            var sum = 0
            var sawUnit = false
            for ch in t {
                if ch.isASCII && ch.isNumber { number.append(ch); continue }
                guard "wdhm".contains(ch), !number.isEmpty else { return .bad(badShape) }
                if !seen.insert(ch).inserted { return .bad("Each unit only once, for example 2d4h5m.") }
                guard let n = Int(number) else { return tooLong }
                if n > maxMinutes { return tooLong }
                let per: Int
                switch ch { case "w": per = 10_080; case "d": per = 1_440; case "h": per = 60; default: per = 1 }
                sum += n * per
                number = ""; sawUnit = true
            }
            guard number.isEmpty, sawUnit else { return .bad(badShape) }
            minutes = sum
        }
        if minutes < 1 { return .bad("At least 1 minute.") }
        if minutes > maxMinutes { return tooLong }
        return .ok(minutes)
    }

    /// 20160 -> "2 weeks", 90 -> "1 h 30 min".
    public static func say(_ minutes: Int) -> String {
        let w = minutes / 10_080, d = minutes % 10_080 / 1_440, h = minutes % 1_440 / 60, m = minutes % 60
        var parts: [String] = []
        if w > 0 { parts.append("\(w) week\(w == 1 ? "" : "s")") }
        if d > 0 { parts.append("\(d) day\(d == 1 ? "" : "s")") }
        if h > 0 { parts.append("\(h) h") }
        if m > 0 { parts.append("\(m) min") }
        return parts.isEmpty ? "0 min" : parts.joined(separator: " ")
    }

    /// The timeout in force: the person's own (kept within the realm's maximum), else the realm's default.
    public static func effective(own: Int?, defaultMinutes: Int, maxMinutes: Int) -> Int {
        let v = (own ?? 0) >= 1 ? own! : defaultMinutes
        return Swift.min(Swift.max(v, 1), Swift.max(1, maxMinutes))
    }

    /// Whether the app was away long enough that the code is asked again.
    public static func shouldAsk(awayMs: Int64, timeoutMinutes: Int) -> Bool { awayMs >= Int64(timeoutMinutes) * 60_000 }
}

/// What a notification says while the app asks for its Entry Code (or would by now): no sender, no subject, no address,
/// no message text. One per account, replaced by the next.
public enum EntryNotice {
    public static let title = "New mail"
    public static func body(count: Int) -> String { count > 1 ? "\(count) new messages" : "" }
    /// Whether a notification's text of this kind may hold anything of a message: never while locked.
    public static func mayShowText(locked: Bool) -> Bool { !locked }
}
