import SwiftUI

/// The tabs follow the active account's suite's index (a switch of account builds them afresh): Mail (its badge the inbox's unread count), Drive, Notes and Search when it lists
/// them, Chat the day it does, Settings always.
/// On an iPad (iOS 18) the tab bar becomes a sidebar.
struct MainView: View {
    @Environment(AppModel.self) private var model
    @State private var tab = "mail"

    var body: some View {
        let index = model.index
        let showAll = index.abilities.isEmpty   // index not loaded yet: show the usual three
        TabView(selection: $tab) {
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
            if index.hasChat {
                ChatView().tabItem { Label("Chat", systemImage: "bubble.left.and.bubble.right") }.tag("chat")
            }
            SettingsView().tabItem { Label("Settings", systemImage: "gearshape") }.tag("settings")
        }
        .modifier(SidebarAdaptable())
        .onChange(of: model.openRequest, initial: true) { _, r in if r != nil { tab = "mail" } }
        .sheet(isPresented: Binding(get: { model.showModifyDomains }, set: { model.showModifyDomains = $0 })) {
            ModifyDomainsView()
        }
    }
}

struct SidebarAdaptable: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) { content.tabViewStyle(.sidebarAdaptable) } else { content }
    }
}
