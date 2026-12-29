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
    static let isDemo = ProcessInfo.processInfo.arguments.contains("-HearthDemoSuite")

    /// The tab `id` on screen, at its root (a route set first opens there instead).
    func choose(tab id: String) {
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
        guard let ctx = active, ctx.index.hasCalendarSuggestions else { return }
        if let s = try? await ctx.api.calendarSuggestions() { mailSuggestions[ctx.id] = s }
    }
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
