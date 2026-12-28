import SwiftUI

/// The tabs follow the active account's suite's index (a switch of account builds them afresh): Mail (its badge the inbox's unread count), Drive, Notes and Search when it lists
/// them; Chat (a page saying when it comes) and Settings always.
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
            // Chat: a page saying when it comes, on every suite
            Tab("Chat", systemImage: "bubble.left.and.bubble.right", value: "chat") { ChatView() }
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
