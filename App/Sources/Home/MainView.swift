import SwiftUI

/// The tabs follow the active account's suite's index (a switch of account builds them afresh): Mail (its badge the inbox's unread count), Drive, Notes and Search when it lists
/// them, Calendar and Contacts when it lists those (never before the index is known: a suite without them would flash them); Chat (a page saying when it comes) and Settings always.
/// On an iPad (iOS 18) the tab bar becomes a sidebar.
struct MainView: View {
    @Environment(AppModel.self) private var model
    @State private var tab = "mail"

    var body: some View {
        Group {
            // the search tab for an iPad only: on an iPhone it turns the bar into a search field and the Search
            // screen's own box and title go
            if #available(iOS 18.0, *), UIDevice.current.userInterfaceIdiom == .pad { tabs18 } else { tabs17 }
        }
        .onChange(of: model.openRequest, initial: true) { _, r in if r != nil { tab = "mail" } }
        .sheet(isPresented: Binding(get: { model.showModifyDomains }, set: { model.showModifyDomains = $0 })) {
            ModifyDomainsView()
        }
    }

    private var showAll: Bool { model.index.abilities.isEmpty }   // index not loaded yet: show the usual ones

    /// An iPad on iOS 18 and later: the top bar sets Search apart as the search tab (an icon at its end), so Mail,
    /// Drive, Notes, Chat and Settings fit beside it (six in a row did not: Settings went behind an arrow).
    @available(iOS 18.0, *)
    private var tabs18: some View {
        let index = model.index
        return TabView(selection: $tab) {
            if showAll || index.hasMail {
                Tab("Mail", systemImage: "envelope", value: "mail") { MailRoot() }
                    .badge(model.mail.inboxUnread)
            }
            if showAll || index.hasDrive {
                Tab("Drive", systemImage: "folder", value: "drive") { DriveRoot() }
            }
            if showAll || index.hasNotes {
                Tab("Notes", systemImage: "note.text", value: "notes") { NotesRoot() }
            }
            // Calendar, Contacts and Chat (a page saying when it comes, on every suite): eight names in a row do not fit
            // the top bar (Settings went behind an arrow), so the bar holds "More": the three under a switch of its own
            if index.hasCalendar || index.hasContacts {
                Tab("More", systemImage: "ellipsis.circle", value: "more") { PadMore() }
            } else {
                Tab("Chat", systemImage: "bubble.left.and.bubble.right", value: "chat") { ChatView() }
            }
            Tab("Settings", systemImage: "gearshape", value: "settings") { SettingsView() }
            if showAll || index.hasSearch {
                Tab("Search", systemImage: "magnifyingglass", value: "search", role: .search) { SearchView() }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
    }

    /// An iPhone (and iOS 17): six tabs, the bar shows Mail, Drive, Notes, Search and More (Chat, Settings).
    private var tabs17: some View {
        let index = model.index
        return TabView(selection: $tab) {
            if showAll || index.hasMail {
                MailRoot().tabItem { Label("Mail", systemImage: "envelope") }.tag("mail")
                    .badge(model.mail.inboxUnread)
            }
            if showAll || index.hasDrive {
                DriveRoot().tabItem { Label("Drive", systemImage: "folder") }.tag("drive")
            }
            if showAll || index.hasNotes {
                NotesRoot().tabItem { Label("Notes", systemImage: "note.text") }.tag("notes")
            }
            if showAll || index.hasSearch {
                SearchView().tabItem { Label("Search", systemImage: "magnifyingglass") }.tag("search")
            }
            // Calendar and Contacts (0.6.0) where the suite lists them: under More on an iPhone, beside Chat and Settings
            if index.hasCalendar {
                CalendarRoot().tabItem { Label("Calendar", systemImage: "calendar") }.tag("calendar")
            }
            if index.hasContacts {
                ContactsRoot().tabItem { Label("Contacts", systemImage: "person.crop.circle") }.tag("contacts")
            }
            ChatView().tabItem { Label("Chat", systemImage: "bubble.left.and.bubble.right") }.tag("chat")
            SettingsView().tabItem { Label("Settings", systemImage: "gearshape") }.tag("settings")
        }
    }
}


/// A tab's navigation stack. Under an iPhone's More (Chat and Settings: six tabs) More's own navigation bar is hidden
/// while the tab is on screen -- it would stand above the tab's own bar as a second one; tapping More again goes back
/// to its list.
struct MoreAwareStack<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        NavigationStack { content }
            .background(MoreBarHider().frame(width: 0, height: 0))
    }
}

private struct MoreBarHider: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ c: Controller, context: Context) {}

    final class Controller: UIViewController {
        private var more: UINavigationController? {
            var p: UIViewController? = parent
            while let v = p { if let t = v as? UITabBarController { return t.moreNavigationController }; p = v.parent }
            return nil
        }
        /// Whether this view sits inside More's navigation controller (not a tab of its own).
        private var underMore: Bool {
            guard let m = more else { return false }
            var p: UIViewController? = parent
            while let v = p { if v === m { return true }; p = v.parent }
            return false
        }
        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            if underMore { more?.setNavigationBarHidden(true, animated: false) }
        }
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            if underMore { more?.setNavigationBarHidden(true, animated: false) }
        }
        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            if underMore { more?.setNavigationBarHidden(false, animated: false) }
        }
    }
}

/// An iPad's "More" (0.6.0): Calendar, Contacts and Chat under a switch at the top, each screen whole beneath it (the
/// contacts with their own split view). One tab in the bar, so no tab of the bar goes behind an arrow.
struct PadMore: View {
    @Environment(AppModel.self) private var model
    @State private var page = "calendar"
    var body: some View {
        VStack(spacing: 0) {
            Picker("Show", selection: $page) {
                if model.index.hasCalendar { Text("Calendar").tag("calendar") }
                if model.index.hasContacts { Text("Contacts").tag("contacts") }
                Text("Chat").tag("chat")
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 420)
            .padding(.horizontal)
            .padding(.vertical, 8)
            .accessibilityIdentifier("padMorePicker")
            Group {
                switch page {
                case "contacts": ContactsRoot()
                case "chat": ChatView()
                default: if model.index.hasCalendar { CalendarRoot() } else { ContactsRoot() }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Theme.background)
    }
}
