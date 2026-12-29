import SwiftUI
import HearthAPI
import HearthCache

/// The address book's changes: every one goes through the account's queue (`ContactsQueue`), is sent at once when
/// the suite answers and waits otherwise -- sent on the network's return, the foreground and the start, with the mail
/// outbox (`AppModel.flushOutbox`). The screens repaint on `tick`.
@MainActor
@Observable
final class ContactsSync {
    static let shared = ContactsSync()
    /// Bumped when the queue or the copy changed (a change queued, a round sent).
    var tick = 0
    private var flushing: Set<String> = []

    static func calls(_ api: SuiteAPI) -> ContactsSender.Calls {
        ContactsSender.Calls(
            create: { try await api.contactCreate($0) },
            update: { try await api.contactUpdate(uid: $0, $1) },
            delete: { try await api.contactDelete(uid: $0) },
            restore: { try await api.contactRestore(uid: $0) },
            star: { uid, on in _ = try await api.contactStar(uid: uid, on: on) })
    }

    /// One round for an account (one at a time per account).
    @discardableResult
    func flush(_ ctx: AccountContext) async -> ContactsSender.Round {
        let queue = ContactsQueue(cache: ctx.cache)
        guard !queue.ops.filter({ !$0.refused }).isEmpty, !flushing.contains(ctx.id) else { return .init() }
        guard ctx.index.abilities.isEmpty || ctx.index.hasContacts else { return .init() }
        flushing.insert(ctx.id)
        defer { flushing.remove(ctx.id) }
        let round = await ContactsSender(queue: queue, calls: Self.calls(ctx.api)).flush()
        if round.sent > 0 || round.refused > 0 { tick += 1 }
        return round
    }

    /// Queue a change made on screen and try to send it now. A refusal that came at once comes back in the suite's
    /// words (and the change leaves the queue: the screen shows the sentence where it was made); nil when sent or
    /// waiting for the network. `renamed` gives a new card's uid as the suite named it.
    struct Outcome { var refused: String?; var waiting: Bool; var uid: String }

    func submit(_ op: ContactOp, in ctx: AccountContext, keepRefused: Bool = false) async -> Outcome {
        let queue = ContactsQueue(cache: ctx.cache)
        let queued = queue.enqueue(op)
        tick += 1
        // a refused change ahead of it would hold nothing up (refused ones are skipped); wait for a round in flight
        while flushing.contains(ctx.id) { try? await Task.sleep(for: .milliseconds(100)) }
        let round = await flush(ctx)
        var uid = round.renamed[queued.uid] ?? queued.uid
        if let r = round.renamed[op.uid] { uid = r }
        if let still = queue.ops.first(where: { $0.id == queued.id }) {
            if still.refused {
                if !keepRefused { queue.discard(still.id); tick += 1 }
                return Outcome(refused: still.lastError ?? String(localized: "The suite refused the change."), waiting: false, uid: uid)
            }
            return Outcome(refused: nil, waiting: true, uid: uid)
        }
        return Outcome(refused: nil, waiting: false, uid: uid)
    }
}

/// Initials in a circle (the list's avatar; the suite's photos are not fetched).
struct Initials: View {
    let name: String
    var size: CGFloat = 36
    var body: some View {
        let letters = name.split(separator: " ").prefix(2).compactMap { $0.first.map(String.init) }.joined().uppercased()
        Text(letters.isEmpty ? "?" : letters)
            .font(.system(size: size * 0.4, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Circle().fill(Theme.accent))
            .accessibilityHidden(true)
    }
}
