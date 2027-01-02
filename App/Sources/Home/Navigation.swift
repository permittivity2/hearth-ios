import SwiftUI
import HearthAPI
import HearthCache

/// A folder of the drive by the chain of folders from the top to it ([] is the top).
struct DriveRoute: Equatable {
    var chain: [DriveItem]
    let id = UUID()
}

/// A note to open, and whether in the editor.
struct NotesRoute: Equatable {
    var note: Note
    var edit: Bool
    let id = UUID()
}

/// 0.8.0: tabs by the model -- each chosen tab is built afresh at its root (a tap on a tab, a tap on the tab already
/// open, or an action that switches: "Open in Drive", "Add to Notes and edit"); never a pushed screen across tabs.
extension AppModel {
    static let isDemo = TestHooks.arguments.contains("-HearthDemoSuite")

    /// The tab `id` on screen, at its root (a route set first opens there instead).
    func choose(tab id: String) {
        if id == "chat" { chatPath = [] }
        tabGeneration[id, default: 0] += 1
        selectedTab = id
    }

    /// Drive, at the folder of `chain` (the folders from the top).
    func openDrive(_ chain: [DriveItem]) {
        driveRoute = DriveRoute(chain: chain)
        choose(tab: "drive")
    }

    /// Notes, at `note`, in the editor when `edit`.
    func openNote(_ note: Note, edit: Bool) {
        notesRoute = NotesRoute(note: note, edit: edit)
        choose(tab: "notes")
    }

    func showToast(_ words: String) {
        toast = words
        let shown = words
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            if self.toast == shown { self.toast = nil }
        }
    }

    /// The account answer again (Settings' space).
    func refreshAccount() async {
        guard let ctx = active, let a = try? await ctx.api.account() else { return }
        ctx.account = a
        ctx.cache.put(Cache.accountKey, a)
    }

    // MARK: the attachment folder (Settings)

    static let defaultAttachmentFolder = "Email Attachments"
    private var attachmentFolderKey: String { "attachmentFolder:\(active?.id ?? "-")" }

    /// The folder attachments are saved into, as its chain from the top; nil: "Email Attachments" at the top.
    var attachmentFolder: [DriveItem]? {
        get {
            guard let d = UserDefaults.standard.data(forKey: attachmentFolderKey), let c = try? JSONDecoder().decode([DriveItem].self, from: d) else { return nil }
            return c
        }
        set {
            if let newValue, let d = try? JSONEncoder().encode(newValue) { UserDefaults.standard.set(d, forKey: attachmentFolderKey) }
            else { UserDefaults.standard.removeObject(forKey: attachmentFolderKey) }
        }
    }

    var attachmentFolderName: String {
        guard let c = attachmentFolder else { return Self.defaultAttachmentFolder }
        return c.last?.name ?? String(localized: "Drive (the top)")
    }

    // MARK: the calendar AI's suggestions for the mail list

    var suggestionsHere: [CalSuggestion] { mailSuggestions[active?.id ?? "-"] ?? [] }

    func loadMailSuggestions() async {
        // a suite that answers one message's suggestions (hearthd 0.124.0) is asked per message, never for them all
        guard let ctx = active, ctx.index.hasCalendarSuggestions, !ctx.index.suggestionsByMessage else { return }
        if let s = try? await ctx.api.calendarSuggestions() { mailSuggestions[ctx.id] = s }
    }

    private func suggestionKey(_ mailbox: String, _ uid: Int64) -> String { "\(active?.id ?? "-")|\(mailbox)|\(uid)" }

    /// The suggestion the app already knows for a message (the long press's "Edit calendar entry"): from the one
    /// message's answer, or from the whole list of an older suite.
    func knownSuggestion(uid: Int64, mailbox: String, messageId: String? = nil) -> CalSuggestion? {
        guard let ctx = active, ctx.index.hasCalendarSuggestions else { return nil }
        if ctx.index.suggestionsByMessage { return messageSuggestions[suggestionKey(mailbox, uid)]?.first }
        return MailToEvent.match(messageId: messageId, mailbox: mailbox, uid: uid, in: suggestionsHere)
    }

    /// The suggestion for this message, asked of the suite: only this message's (by Message-ID, else folder and UID)
    /// where the suite answers that, else matched in the whole list.
    func suggestion(for m: MailMessage?, uid: Int64, mailbox: String) async -> CalSuggestion? {
        guard let ctx = active, ctx.index.hasCalendarSuggestions else { return nil }
        if ctx.index.suggestionsByMessage {
            guard let s = try? await ctx.api.calendarSuggestions(messageId: m?.messageId, uid: uid, mailbox: mailbox) else {
                return messageSuggestions[suggestionKey(mailbox, uid)]?.first
            }
            messageSuggestions[suggestionKey(mailbox, uid)] = s
            return s.first
        }
        await loadMailSuggestions()
        return MailToEvent.match(messageId: m?.messageId, mailbox: mailbox, uid: uid, in: suggestionsHere)
    }

    /// After a save or a dismissal: what was known is asked afresh.
    func forgetSuggestions() { messageSuggestions = [:] }
}

/// The toast over the tab bar.
struct ToastOverlay: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        VStack {
            Spacer()
            if let t = model.toast {
                Text(t)
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.bottom, 70)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .accessibilityIdentifier("toast")
            }
        }
        .animation(.easeInOut(duration: 0.2), value: model.toast)
        .allowsHitTesting(false)
    }
}

/// The bar over the tab bar after a move (`MailBar`): "Archived" with Undo, or a refusal in the suite's words, until
/// it is used, closed, or for eight seconds (a refusal twelve). The bar itself takes taps; the rest passes through.
struct MailBarOverlay: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        VStack {
            Spacer()
            if let bar = model.mailBar {
                HStack(spacing: 12) {
                    Text(bar.words)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(bar.isError ? Color.red : Color.primary)
                        .lineLimit(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("mailBarText")
                    if let undo = bar.undo {
                        Button("Undo") { Task { await model.undo(undo) } }
                            .font(.subheadline.weight(.bold))
                            .accessibilityIdentifier("mailBarUndo")
                    }
                    Button { model.mailBar = nil } label: { Image(systemName: "xmark") }
                        .foregroundStyle(Theme.secondaryText)
                        .accessibilityLabel("Close")
                        .accessibilityIdentifier("mailBarClose")
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                .shadow(radius: 4, y: 2)
                .padding(.horizontal, 12)
                .padding(.bottom, 64)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("mailBar")
                .task(id: bar.id) {
                    // `-HearthBarSeconds N` (the UI tests on a slow runner) keeps the bar up for N seconds instead
                    let fixed = UserDefaults.standard.double(forKey: "HearthBarSeconds")
                    try? await Task.sleep(for: .seconds(fixed > 0 ? fixed : (bar.isError ? 12 : 8)))
                    if model.mailBar?.id == bar.id { model.mailBar = nil }
                }
            }
        }
        .animation(.easeInOut(duration: 0.2), value: model.mailBar)
    }
}

/// A calendar entry from a message (the mail list's long press): the calendars first, then the editor filled in.
struct MailEventSheet: View {
    @Environment(AppModel.self) private var model
    let prefill: EventPrefill
    @State private var cm = CalendarModel()
    @State private var ready = false
    var body: some View {
        Group {
            if ready { EventEditor(target: EventEditTarget(prefill: prefill), cm: cm) } else { ProgressView() }
        }
        .task { await cm.loadCalendars(model); ready = true }
        .onDisappear { if cm.tick > 0 { model.showToast(cm.notice ?? String(localized: "Saved to your calendar.")) } }
    }
}
