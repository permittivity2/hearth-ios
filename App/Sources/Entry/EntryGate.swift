import SwiftUI
import HearthAPI
import HearthEntry

/// The Entry Code's gate: whether the app is closed behind it now, when it asks again, and the one place every try goes
/// through. Phones only, optional, and a gate, not encryption (`docs/entry-code.md`): nothing else opens the app -- not Face
/// ID, not the phone's own lock screen.
///
/// When it asks: on a cold start (the process is new), after the app was away for the entry timeout (the realm's default,
/// 15 minutes, or the person's own, up to the realm's maximum, 28 days), and after the hidden lock (a long press on the
/// title). The time away is the monotonic clock's, so a wall clock set back does not keep the app open.
@MainActor
@Observable
final class EntryGate {
    /// Closed behind the code right now.
    private(set) var locked: Bool
    private(set) var hasCode: Bool
    private(set) var kind: EntryKind?
    /// The answer to the first offer is still to come (set one, or "Not now").
    private(set) var offerPending: Bool
    /// After "Forgot it?" signed in again: the person is choosing a new code (the gate shows only that).
    var choosingNew = false
    /// A sign-in for "Forgot it?" is running.
    var forgotBusy = false
    var forgotError: String?
    /// The old lock (Face ID / the phone's passcode) was on before this version: the offer says it is gone.
    let hadOldLock: Bool

    private let vault: EntryVault
    private let clock: EntryClock
    private var awayAt: Int64?
    /// The realm's numbers of the active account (from the model).
    @ObservationIgnored var rulesSource: () -> EntryCodeRules = { EntryCodeRules() }
    var rules: EntryCodeRules { rulesSource() }
    /// Called after a hidden lock or a timeout closes the app: chat closes in memory.
    @ObservationIgnored var onClosed: (() -> Void)?
    /// Called after the right code: chat opens again by itself.
    @ObservationIgnored var onOpened: (() -> Void)?

    init(storage: EntryStorage = KeychainEntryStorage(), clock: EntryClock = SystemEntryClock()) {
        let v = EntryVault(storage: storage, clock: clock)
        vault = v
        self.clock = clock
        // the old Face ID / passcode lock of 0.10.x-0.14.x is gone: a stored "on" is remembered for the offer's sentence only
        let defaults = UserDefaults.standard
        let old = defaults.object(forKey: "lockEnabled") as? Bool == true
        if old { defaults.set(true, forKey: Self.oldLockKey) }
        defaults.removeObject(forKey: "lockEnabled")
        hadOldLock = defaults.bool(forKey: Self.oldLockKey)
        hasCode = v.hasCode
        kind = v.kind
        locked = v.hasCode          // a cold start always asks
        offerPending = !v.offerAnswered
    }

    static let oldLockKey = "entryOldLockWasOn"

    // MARK: numbers

    var maxMinutes: Int { rules.effectiveMax }
    var ownMinutes: Int? { vault.timeoutMinutes }
    var timeoutMinutes: Int { EntryTimeout.effective(own: vault.timeoutMinutes, defaultMinutes: rules.effectiveDefault, maxMinutes: rules.effectiveMax) }

    func remainingMs() -> Int64 { vault.remainingMs() }

    private func sync() {
        hasCode = vault.hasCode
        kind = vault.kind
        offerPending = !vault.offerAnswered
    }

    // MARK: when it asks

    /// The app started and the accounts were read: with none attached there is nothing to guard (a code left by an install
    /// whose accounts are gone is removed).
    func started(hasAccounts: Bool) {
        if !hasAccounts { reset() } else { locked = vault.hasCode }
    }

    func wentToBackground() { if awayAt == nil { awayAt = clock.mono() } }

    func cameBack() {
        defer { awayAt = nil }
        guard vault.hasCode, !locked, let a = awayAt else { return }
        if EntryTimeout.shouldAsk(awayMs: clock.mono() - a, timeoutMinutes: timeoutMinutes) { close() }
    }

    /// Whether the app is, or by now would be, asking for the code: what a background check reads before it writes the text
    /// of a notification (nothing of a message shows then).
    var asksNow: Bool {
        guard vault.hasCode else { return false }
        if locked { return true }
        if let a = awayAt { return EntryTimeout.shouldAsk(awayMs: clock.mono() - a, timeoutMinutes: timeoutMinutes) }
        return false
    }

    /// The hidden lock (a long press on the title) and the timeout: closed at once.
    func hiddenLock() { if vault.hasCode { close() } }

    private func close() {
        guard !locked else { return }
        locked = true
        onClosed?()
    }

    // MARK: tries

    func check(kind: EntryKind, text: String, picks: [String]) -> EntryResult {
        let r = vault.check(kind: kind, text: text, picks: picks)
        if r == .opened { opened() }
        return r
    }

    /// A check that does not open the app (Settings asking for the code before a change).
    func verify(kind: EntryKind, text: String, picks: [String]) -> EntryResult {
        vault.check(kind: kind, text: text, picks: picks)
    }

    private func opened() {
        guard locked else { return }
        locked = false
        onOpened?()
    }

    // MARK: setting, changing, turning off

    @discardableResult
    func set(kind: EntryKind, text: String, picks: [String]) -> Bool {
        let ok = vault.set(kind: kind, text: text, picks: picks)
        sync()
        if ok { choosingNew = false; forgotError = nil; opened() }
        return ok
    }

    func turnOff() {
        vault.clear()
        sync()
        locked = false
    }

    func answerOfferNotNow() { vault.answerOffer(); sync() }

    func setTimeout(minutes: Int) { vault.timeoutMinutes = minutes }

    /// The last account signed out, by any route: nothing is left to guard, nothing is kept.
    func reset() {
        vault.reset()
        UserDefaults.standard.removeObject(forKey: Self.oldLockKey)
        choosingNew = false
        locked = false
        sync()
    }
}
