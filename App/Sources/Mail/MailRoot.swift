import SwiftUI
import HearthAPI
import HearthCache

/// Mail: folders | the folder's headers | the message. A split view on an iPad, a stack on an iPhone.
struct MailRoot: View {
    @Environment(AppModel.self) private var model
    @State private var folder: String = "INBOX"
    @State private var selection: MailSelection?
    @State private var compose: ComposeDraft?
    @State private var visibility: NavigationSplitViewVisibility = .doubleColumn
    /// On an iPhone the stack opens on the folder's list (INBOX), not on the folders.
    @State private var compactColumn: NavigationSplitViewColumn = .content

    @Environment(\.horizontalSizeClass) private var sizeClass
    private var folders: [Mailbox] { model.mail.folders }

    var body: some View {
        Group {
            if sizeClass == .compact { phone } else { split }
        }
        .sheet(item: $compose) { draft in
            ComposeView(draft: draft)
        }
        .task(id: model.refreshTick) { await model.loadFolders() }
        // a notification's tap: its message (the account was switched to first)
        .onChange(of: model.openRequest, initial: true) { _, route in
            guard let route, route.account == model.active?.id else { return }
            folder = route.mailbox
            selection = MailSelection(mailbox: route.mailbox, uid: route.uid)
            model.openRequest = nil
        }
    }

    /// An iPhone: the folder's list, the folders in a menu, the message pushed.
    private var phone: some View {
        NavigationStack {
            MailList(mailbox: folder, folders: folders, selection: $selection, compose: $compose)
                .id(folder)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Menu {
                            Picker("Folder", selection: $folder) {
                                ForEach(FolderList.sorted(folders), id: \.name) { f in
                                    if let u = f.unseen, u > 0 { Text("\(f.name) (\(u))").tag(f.name) } else { Text(f.name).tag(f.name) }
                                }
                            }
                        } label: { Image(systemName: "folder") }
                        .accessibilityLabel("Folders")
                        .accessibilityIdentifier("folderMenu")
                    }
                }
                .navigationDestination(item: $selection) { sel in
                    MessageView(mailbox: sel.mailbox, uid: sel.uid, folders: folders, compose: $compose) { selection = nil }
                }
        }
    }

    /// An iPad: folders | list | message.
    private var split: some View {
        NavigationSplitView(columnVisibility: $visibility, preferredCompactColumn: $compactColumn) {
            FolderList(folders: folders, selection: Binding(get: { folder }, set: { if let v = $0 { folder = v } }))
                // a folder picked: its list in front (the folders' overlay closes on an iPad in portrait)
                .onChange(of: folder) { _, _ in compactColumn = .content; visibility = .doubleColumn }
                .navigationTitle("Folders")
        } content: {
            MailList(mailbox: folder, folders: folders, selection: $selection, compose: $compose, inSplit: true)
                .id(folder)
        } detail: {
            if let selection {
                MessageView(mailbox: selection.mailbox, uid: selection.uid, folders: folders, compose: $compose) {
                    self.selection = nil
                }
                // a change of Settings' Remote content or Show messages as opens it afresh
                .id("\(selection)|\(model.remotePolicy.rawValue)|\(model.showAs.rawValue)")
            } else {
                EmptyState(systemImage: "envelope.open", text: "No message selected")
            }
        }
        .tint(Theme.tint)
    }
}

struct MailSelection: Hashable { let mailbox: String; let uid: Int64 }

struct FolderList: View {
    let folders: [Mailbox]
    @Binding var selection: String?

    var body: some View {
        List(selection: $selection) {
            ForEach(sorted, id: \.name) { box in
                HStack {
                    Label(box.name, systemImage: icon(box.role))
                    Spacer()
                    if let u = box.unseen, u > 0 { Text("\(u)").font(.footnote.bold()).foregroundStyle(Theme.tint) }
                }
                .tag(box.name)
                .hearthRow()
                .accessibilityIdentifier("folder-\(box.name)")
            }
        }
        .hearthList()
    }

    private var sorted: [Mailbox] { Self.sorted(folders) }

    static func sorted(_ folders: [Mailbox]) -> [Mailbox] {
        let order = ["inbox": 0, "drafts": 1, "sent": 2, "archive": 3, "junk": 4, "trash": 5]
        let list = folders.isEmpty ? [Mailbox(name: "INBOX", role: "inbox")] : folders
        return list.sorted { (order[$0.role ?? ""] ?? 9, $0.name) < (order[$1.role ?? ""] ?? 9, $1.name) }
    }

    private func icon(_ role: String?) -> String {
        switch role {
        case "inbox": return "tray"
        case "drafts": return "doc"
        case "sent": return "paperplane"
        case "archive": return "archivebox"
        case "junk": return "xmark.bin"
        case "trash": return "trash"
        default: return "folder"
        }
    }
}
