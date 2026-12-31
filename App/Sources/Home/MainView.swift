import SwiftUI
import HearthAPI
import HearthCache

/// The tabs follow the active account's suite's index (a switch of account builds them afresh): Mail (its badge the
/// inbox's unread count), Drive, Notes and Search when it lists them, Calendar and Contacts when it lists those (never
/// before the index is known: a suite without them would flash them); Chat (a page saying when it comes) and Settings
/// always. Their order is the person's, per account on this device (Settings, Tab order; `TabOrder`), Search, Mail,
/// Chat, Calendar, Drive, Contacts, Notes, Settings by default; the app opens on Mail whatever the order.
struct MainView: View {
    @Environment(AppModel.self) private var model

    /// Every choice of a tab -- another one, or the one open -- shows it at its root (`AppModel.choose`): the tab's
    /// screens are built afresh, so a message left open, a folder deep in the drive or a note behind an editor is not
    /// what a tap on the tab shows; the tab's lists come from the copy on the device at once.
    private var tab: Binding<String> {
        Binding(get: { model.selectedTab }, set: { model.choose(tab: $0) })
    }

    var body: some View {
        Group {
            // the search tab for an iPad only: on an iPhone it turns the bar into a search field and the Search
            // screen's own box and title go
            if #available(iOS 18.0, *), UIDevice.current.userInterfaceIdiom == .pad { tabs18 } else { tabs17 }
        }
        .overlay { ToastOverlay() }
        .overlay { MailBarOverlay() }
        .overlay(alignment: .topLeading) {
            // the UI tests read which tab the model holds (a demo run only)
            if AppModel.isDemo {
                Text("\(model.selectedTab)-\(model.tabGeneration[model.selectedTab, default: 0])").font(.system(size: 1)).opacity(0.02)
                    .accessibilityIdentifier("tabState").allowsHitTesting(false)
            }
        }
        .sheet(isPresented: Binding(get: { model.showModifyDomains }, set: { model.showModifyDomains = $0 })) {
            ModifyDomainsView()
        }
    }

    /// The tabs in the person's order (`TabOrder`), only those this suite offers.
    private var order: [String] {
        let _ = model.tabOrderTick
        return TabOrder.load(account: model.active?.id ?? "-", available: TabCatalog.available(model.index))
    }

    /// An iPad on iOS 18 and later: the top bar sets Search apart as the search tab (an icon at its end), so the first
    /// four of the person's order fit beside it, then More (the rest under a switch of its own: eight names in a row do
    /// not fit, Settings went behind an arrow).
    @available(iOS 18.0, *)
    private var tabs18: some View {
        let all = order
        let plain = all.filter { $0 != "search" }
        var bar = Array(plain.prefix(4))
        var rest = Array(plain.dropFirst(4))
        if rest.count == 1 { bar += rest; rest = [] }
        let sel = model.selectedTab
        // a tab past the bar's four (Drive by "Open in Drive", say) is the More tab with that page on top
        let moreTab = Binding<String>(get: { rest.contains(model.selectedTab) ? "more" : model.selectedTab }, set: { model.choose(tab: $0) })
        let moreKey = rest.contains(sel) ? "\(sel)-\(model.tabGeneration[sel, default: 0])" : "more-\(model.tabGeneration["more", default: 0])"
        return TabView(selection: moreTab) {
            ForEach(bar, id: \.self) { id in
                Tab(TabCatalog.title(id), systemImage: TabCatalog.icon(id), value: id) { TabPage(generation: model.tabGeneration[id, default: 0]) { TabCatalog.view(id) } }
                    .badge(id == "mail" ? model.mail.inboxUnread : id == "chat" ? model.chatUnread : 0)
            }
            if !rest.isEmpty {
                Tab("More", systemImage: "ellipsis.circle", value: "more") { TabPage(generation: moreKey) { PadMore(pages: rest, first: rest.contains(sel) ? sel : nil) } }
            }
            if all.contains("search") {
                Tab("Search", systemImage: "magnifyingglass", value: "search", role: .search) { TabPage(generation: model.tabGeneration["search", default: 0]) { SearchView() } }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .id(all.joined(separator: ","))
    }

    /// An iPhone (and iOS 17): the bar shows the first four of the person's order and More (the rest). More is the
    /// app's own (0.8.0), not UIKit's: UIKit's never told SwiftUI which of its pages was chosen, so a page under it
    /// kept the screen it was left on (a folder deep in the drive) -- now every choice goes through the model.
    private var tabs17: some View {
        let order = self.order
        let bar = order.count > 5 ? Array(order.prefix(4)) : order
        let rest = order.count > 5 ? Array(order.dropFirst(4)) : []
        let sel = model.selectedTab
        let selection = Binding<String>(get: { rest.contains(model.selectedTab) ? "more" : model.selectedTab }, set: { model.choose(tab: $0) })
        let moreKey = rest.contains(sel) ? "\(sel)-\(model.tabGeneration[sel, default: 0])" : "more-\(model.tabGeneration["more", default: 0])"
        return TabView(selection: selection) {
            ForEach(bar, id: \.self) { id in
                TabPage(generation: model.tabGeneration[id, default: 0]) { TabCatalog.view(id) }
                    .tabItem { Label(TabCatalog.title(id), systemImage: TabCatalog.icon(id)) }
                    .tag(id)
                    .badge(id == "mail" ? model.mail.inboxUnread : id == "chat" ? model.chatUnread : 0)
            }
            if !rest.isEmpty {
                TabPage(generation: moreKey) { PhoneMore(pages: rest) }
                    .tabItem { Label("More", systemImage: "ellipsis") }
                    .tag("more")
                    .badge(rest.contains("mail") ? model.mail.inboxUnread : 0)
            }
        }
        // a new order builds the bar afresh: iOS 26's tab bar controller kept its old order when only moved
        .id(order.joined(separator: ","))
    }
}

/// A tab's page, built afresh when `generation` changes (every choice of the tab, `AppModel.choose`), inside a
/// container that stays. A new identity on the tab's own root (its NavigationStack) makes iOS 18's UIKit throw
/// "Layout requested for visible navigation bar ... when the top item belongs to a different navigation bar ...
/// possibly from a client attempt to nest wrapped navigation controllers" (an uncaught
/// NSInternalInconsistencyException: the app ends) the next time the tab shows -- 0.10.0 on an iPhone XR with
/// iOS 18.7 at the second choice of any tab, Mail (open at launch) at once. So `.id` goes below the ZStack, never on
/// a tab's root; iOS 17 and 26 are the same either way.
struct TabPage<Generation: Hashable, Content: View>: View {
    let generation: Generation
    @ViewBuilder var content: Content
    var body: some View {
        ZStack { content.id(generation) }
    }
}

/// An iPhone's More: the tabs past the bar's four in the person's order, as a list; a page chosen fills the tab
/// (the More tab tapped again: the list).
struct PhoneMore: View {
    @Environment(AppModel.self) private var model
    let pages: [String]
    var body: some View {
        if pages.contains(model.selectedTab) {
            TabCatalog.view(model.selectedTab)
        } else {
            NavigationStack {
                List {
                    ForEach(pages, id: \.self) { id in
                        Button { model.choose(tab: id) } label: {
                            Label(TabCatalog.title(id), systemImage: TabCatalog.icon(id)).foregroundStyle(.primary)
                        }
                        .hearthRow()
                        .accessibilityIdentifier("more-\(id)")
                    }
                }
                .hearthList()
                .navigationTitle("More")
            }
        }
    }
}

/// The tabs: their names, icons and screens, and which a suite offers.
enum TabCatalog {
    static func available(_ index: AbilityIndex) -> [String] {
        let showAll = index.abilities.isEmpty   // index not loaded yet: the usual ones
        var out: [String] = []
        if showAll || index.hasSearch { out.append("search") }
        if showAll || index.hasMail { out.append("mail") }
        out.append("chat")
        if index.hasCalendar { out.append("calendar") }
        if showAll || index.hasDrive { out.append("drive") }
        if index.hasContacts { out.append("contacts") }
        if showAll || index.hasNotes { out.append("notes") }
        out.append("settings")
        return out
    }

    static func title(_ id: String) -> LocalizedStringKey {
        switch id {
        case "search": "Search"
        case "mail": "Mail"
        case "chat": "Chat"
        case "calendar": "Calendar"
        case "drive": "Drive"
        case "contacts": "Contacts"
        case "notes": "Notes"
        default: "Settings"
        }
    }

    static func icon(_ id: String) -> String {
        switch id {
        case "search": "magnifyingglass"
        case "mail": "envelope"
        case "chat": "bubble.left.and.bubble.right"
        case "calendar": "calendar"
        case "drive": "folder"
        case "contacts": "person.crop.circle"
        case "notes": "note.text"
        default: "gearshape"
        }
    }

    @MainActor @ViewBuilder static func view(_ id: String) -> some View {
        switch id {
        case "search": SearchView()
        case "mail": MailRoot()
        case "chat": ChatView()
        case "calendar": CalendarRoot()
        case "drive": DriveRoot()
        case "contacts": ContactsRoot()
        case "notes": NotesRoot()
        default: SettingsView()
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

struct MoreBarHider: UIViewControllerRepresentable {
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

/// An iPad's "More": the tabs past the bar's four in the person's order, under a switch at the top, each screen
/// whole beneath it (the contacts with their own split view). One tab in the bar, so no tab of the bar goes behind an
/// arrow.
struct PadMore: View {
    let pages: [String]
    @State private var page: String?
    init(pages: [String], first: String? = nil) { self.pages = pages; _page = State(initialValue: first) }
    var body: some View {
        let shown = page.flatMap { pages.contains($0) ? $0 : nil } ?? pages.first ?? "settings"
        VStack(spacing: 0) {
            Picker("Show", selection: Binding(get: { shown }, set: { page = $0 })) {
                ForEach(pages, id: \.self) { Text(TabCatalog.title($0)).tag($0) }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 520)
            .padding(.horizontal)
            .padding(.vertical, 8)
            .accessibilityIdentifier("padMorePicker")
            TabCatalog.view(shown)
                .id(shown)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Theme.background)
    }
}
