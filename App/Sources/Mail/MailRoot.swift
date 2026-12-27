import SwiftUI
import HearthAPI
import HearthCache

/// Mail: folders | the folder's headers | the message. A split view on an iPad, a stack on an iPhone.
struct MailRoot: View {
    @Environment(AppModel.self) private var model
    @State private var folders: [Mailbox] = []
    @State private var folder: String = "INBOX"
    @State private var selection: MailSelection?
    @State private var compose: ComposeDraft?
    @State private var visibility: NavigationSplitViewVisibility = .doubleColumn
    /// On an iPhone the stack opens on the folder's list (INBOX), not on the folders.
    @State private var compactColumn: NavigationSplitViewColumn = .content

    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        Group {
            if sizeClass == .compact { phone } else { split }
        }
        .sheet(item: $compose) { draft in
            ComposeView(draft: draft)
        }
        .task(id: model.refreshTick) { await loadFolders() }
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
                                ForEach(FolderList.sorted(folders), id: \.name) { Text($0.name).tag($0.name) }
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
                .onChange(of: folder) { _, _ in compactColumn = .content }
                .navigationTitle("Folders")
        } content: {
            MailList(mailbox: folder, folders: folders, selection: $selection, compose: $compose)
                .id(folder)
        } detail: {
            if let selection {
                MessageView(mailbox: selection.mailbox, uid: selection.uid, folders: folders, compose: $compose) {
                    self.selection = nil
                }
                .id(selection)
            } else {
                EmptyState(systemImage: "envelope.open", text: "No message selected")
            }
        }
        .tint(Theme.tint)
    }

    private func loadFolders() async {
        if folders.isEmpty, let cached = model.cache.get(Cache.mailboxesKey, as: [Mailbox].self) { folders = cached.value }
        guard let api = model.api else { return }
        if let fresh = try? await api.mailboxes() {
            folders = fresh
            model.cache.put(Cache.mailboxesKey, fresh)
        }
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
