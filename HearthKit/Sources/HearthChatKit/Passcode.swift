import Foundation

/// The Hearth passcode's kinds and the minimums the core enforces (`passcodeRules()` of hearth-chat-core; the app
/// passes them in, so this file holds no number of its own beyond the defaults the tests use).
public struct PasscodeLimits: Sendable, Equatable {
    public var minPin: Int
    public var minPassphrase: Int
    public var minAnimals: Int
    public var maxAnimals: Int
    public var freeAttempts: Int
    public var minWipeAfter: Int
    public init(minPin: Int = 6, minPassphrase: Int = 12, minAnimals: Int = 7, maxAnimals: Int = 10, freeAttempts: Int = 4, minWipeAfter: Int = 5) {
        self.minPin = minPin; self.minPassphrase = minPassphrase; self.minAnimals = minAnimals; self.maxAnimals = maxAnimals
        self.freeAttempts = freeAttempts; self.minWipeAfter = minWipeAfter
    }
}

public enum PasscodeKindChoice: String, Sendable, CaseIterable, Identifiable {
    /// `.words` is the passcode since chat release 1 (four words Hearth generates); `.pin` and `.passphrase` remain only
    /// to describe an alpha store (which is erased at the reset, never opened); `.animals` (exactly ten) is the
    /// alternative behind "More options".
    case words, pin, passphrase, animals
    public var id: String { rawValue }
    public var label: String {
        switch self { case .words: "Four words"; case .pin: "PIN"; case .passphrase: "Passphrase"; case .animals: "Animals" }
    }
}

/// When chat asks for the passcode again: every open (the default), once a day, once a week -- and always after the
/// phone restarted, whatever is chosen (the core's boot check).
public enum UnlockWindowChoice: String, Sendable, CaseIterable, Identifiable {
    case everyOpen, daily, weekly
    public var id: String { rawValue }
    public var label: String {
        switch self { case .everyOpen: "Every time chat opens"; case .daily: "Once a day"; case .weekly: "Once a week" }
    }
    public var words: String {
        switch self { case .everyOpen: "every time chat opens"; case .daily: "once a day"; case .weekly: "once a week" }
    }
}

/// The 24 animals in the core's fixed order (`animalNames()`): their indexes are the passcode, never reorder.
public enum Animals {
    public static let names = [
        "dog", "cat", "gerbil", "hamster", "monkey", "elephant", "giraffe", "penguin", "badger", "lion", "water-buffalo", "snake",
        "butterfly", "ant", "grasshopper", "scorpion", "raccoon", "marmot", "turkey", "black-bear", "camel-spider", "octopus", "owl", "frog",
    ]
    /// "water-buffalo" -> "Water buffalo" (the tile's label and its spoken name).
    public static func label(_ name: String) -> String {
        let s = name.replacingOccurrences(of: "-", with: " ")
        return s.prefix(1).uppercased() + s.dropFirst()
    }
    /// The order the grid shows this time: a uniform random permutation of 0..<n (Fisher-Yates).
    public static func shuffled<G: RandomNumberGenerator>(_ n: Int = 24, using g: inout G) -> [Int] {
        var a = Array(0..<n)
        if n > 1 { for i in stride(from: n - 1, to: 0, by: -1) { a.swapAt(i, Int.random(in: 0...i, using: &g)) } }
        return a
    }
    public static func shuffled(_ n: Int = 24) -> [Int] {
        var g = SystemRandomNumberGenerator()
        return shuffled(n, using: &g)
    }
}

/// The animal grid's picks: in order, each animal once, up to the maximum.
public struct AnimalPicks: Sendable, Equatable {
    public private(set) var picks: [Int] = []
    public let max: Int
    public init(max: Int) { self.max = max }
    /// Adds `animal` (an index into `Animals.names`); false when it is picked already or the grid is full.
    @discardableResult
    public mutating func pick(_ animal: Int) -> Bool {
        guard (0..<Animals.names.count).contains(animal), !picks.contains(animal), picks.count < max else { return false }
        picks.append(animal); return true
    }
    public mutating func removeLast() { if !picks.isEmpty { picks.removeLast() } }
    public mutating func clear() { picks.removeAll() }
    public func position(of animal: Int) -> Int? { picks.firstIndex(of: animal).map { $0 + 1 } }
    /// The bytes the core takes (`Passcode.animals(picks:)`).
    public var bytes: Data { Data(picks.map { UInt8($0) }) }
}

/// What the person typed or picked for one passcode, and what is wrong with it in words (the web client's
/// `problem()`, word for word, with the phone's minimums).
public struct PasscodeEntry: Sendable, Equatable {
    public var kind: PasscodeKindChoice
    public var text: String = ""
    public var animals: AnimalPicks

    public init(kind: PasscodeKindChoice, limits: PasscodeLimits) {
        self.kind = kind
        animals = AnimalPicks(max: limits.maxAnimals)
    }

    public func problem(_ limits: PasscodeLimits) -> String? {
        switch kind {
        case .words:
            return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Type your four words." : nil
        case .pin:
            if text.contains(where: { !("0"..."9").contains($0) }) { return "A PIN is digits only." }
            if text.count < limits.minPin { return "A PIN has at least \(limits.minPin) digits." }
            return nil
        case .passphrase:
            if text.precomposedStringWithCanonicalMapping.count < limits.minPassphrase { return "A passphrase has at least \(limits.minPassphrase) characters." }
            return nil
        case .animals:
            if animals.picks.count < limits.minAnimals { return "Pick at least \(limits.minAnimals) animals, in an order you will remember." }
            if animals.picks.count > limits.maxAnimals { return "Pick at most \(limits.maxAnimals) animals." }
            return nil
        }
    }

    /// The same passcode (the confirmation).
    public func matches(_ other: PasscodeEntry) -> Bool {
        guard kind == other.kind else { return false }
        switch kind {
        case .animals: return animals.picks == other.animals.picks
        case .passphrase: return text.precomposedStringWithCanonicalMapping == other.text.precomposedStringWithCanonicalMapping
        case .pin, .words: return text == other.text
        }
    }

    public var isEmpty: Bool { kind == .animals ? animals.picks.isEmpty : text.isEmpty }

    /// Forget what was typed (after use: the passcode is kept in no field longer than needed).
    public mutating func wipe() { text = ""; animals.clear() }
}

/// The first-use and change-passcode screens' steps: choose a kind, enter it, enter it again; a mismatch goes back to
/// the second entry with the reason. Pure state, tested without the core.
public struct PasscodeSetup: Sendable, Equatable {
    public enum Step: Sendable, Equatable { case enter, confirm, ready }
    public let limits: PasscodeLimits
    public private(set) var step: Step = .enter
    public private(set) var first: PasscodeEntry
    public var second: PasscodeEntry
    public private(set) var error: String?

    public init(kind: PasscodeKindChoice = .animals, limits: PasscodeLimits) {
        self.limits = limits
        first = PasscodeEntry(kind: kind, limits: limits)
        second = PasscodeEntry(kind: kind, limits: limits)
    }

    public var kind: PasscodeKindChoice { first.kind }

    /// Another kind: everything typed goes.
    public mutating func choose(_ kind: PasscodeKindChoice) {
        first = PasscodeEntry(kind: kind, limits: limits)
        second = PasscodeEntry(kind: kind, limits: limits)
        step = .enter; error = nil
    }

    public mutating func edit(_ f: (inout PasscodeEntry) -> Void) {
        if step == .enter { f(&first) } else { f(&second) }
        error = nil
    }

    public var current: PasscodeEntry { step == .enter ? first : second }

    /// The first entry done: to the confirmation (or its problem).
    public mutating func next() {
        switch step {
        case .enter:
            if let p = first.problem(limits) { error = p; return }
            step = .confirm; error = nil
        case .confirm:
            if !first.matches(second) {
                error = kind == .animals ? "The second pick was not the same animals in the same order. Pick them again."
                    : kind == .words ? StrictSetup.mismatch
                    : "The two \(kind == .pin ? "PINs" : "passphrases") are not the same."
                second.wipe()
                return
            }
            step = .ready; error = nil
        case .ready: break
        }
    }

    public mutating func back() {
        second.wipe()
        if step == .confirm || step == .ready { step = .enter }
        error = nil
    }

    public mutating func wipe() { first.wipe(); second.wipe(); step = .enter }
}

/// The strength line's word for an estimate in bits (the web client's thresholds).
public enum PasscodeStrength {
    public static func word(bits: Double) -> String {
        if bits < 20 { return "weak" }
        if bits < 30 { return "fair" }
        if bits < 45 { return "good" }
        return "strong"
    }
    public static func line(bits: Double) -> String {
        "Strength: \(word(bits: bits)) (about \(Int(bits.rounded())) bits)."
    }
}

/// "30 seconds", "5 minutes", "2 hours": a wait in words.
public enum WaitWords {
    public static func duration(ms: UInt64) -> String {
        let s = Int((Double(ms) / 1000).rounded(.up))
        if s < 60 { return s == 1 ? "1 second" : "\(s) seconds" }
        let m = Int((Double(s) / 60).rounded(.up))
        if m < 60 { return m == 1 ? "1 minute" : "\(m) minutes" }
        let h = Int((Double(m) / 60).rounded(.up))
        return h == 1 ? "1 hour" : "\(h) hours"
    }
}
