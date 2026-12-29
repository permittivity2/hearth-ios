import SwiftUI
import PhotosUI
import QuickLook
import UniformTypeIdentifiers
import HearthAPI
import HearthCache

/// Drive's stack. "Open in Drive" (an attachment saved) chooses the tab with a route: the stack opens on that folder,
/// its folders behind it (Back walks up to the top), never a screen pushed from another tab.
struct DriveRoot: View {
    @Environment(AppModel.self) private var model
    @State private var path: [DriveItem] = []
    var body: some View {
        NavigationStack(path: $path) {
            DriveFolder(folderId: nil, title: String(localized: "Drive"))
        }
        .onChange(of: model.driveRoute, initial: true) { _, r in
            guard let r else { return }
            path = r.chain
            model.driveRoute = nil
        }
    }
}

/// One drive folder by id: folders first, then files; open (Quick Look) or save to Downloads; upload from Photos or
/// Files (in parts over 64 MB); new folder; rename; trash; a share link.
struct DriveFolder: View {
    @Environment(AppModel.self) private var model
    let folderId: Int64?
    let title: String

    @State private var items: [DriveItem] = []
    @State private var updated: Date?
    @State private var error: String?
    @State private var loading = false
    @State private var busy: String?
    @State private var progress: Double?
    @State private var preview: URL?
    @State private var importing = false
    @State private var photo: PhotosPickerItem?
    @State private var showPhotos = false
    @State private var naming: Naming?
    @State private var nameText = ""
    @State private var sharing: Shareable?
    @State private var shareNotice: String?
    @State private var tick = 0
    /// Select: several rows at once (Move to, Copy to, Trash).
    @State private var selecting = false
    @State private var picked = Set<Int64>()
    /// Move to / Copy to: the folder picker for these items.
    @State private var transfer: Transfer?
    /// A move refused for a name taken there: "Keep both" moves them with "name (2)".
    @State private var clash: Clash?
    /// What the suite said of a copy or move (or why it refused).
    @State private var notice: String?
    @State private var refusal: String?

    enum Kind { case move, copy }
    struct Transfer: Identifiable { let id = UUID(); let kind: Kind; let items: [DriveItem] }
    struct Clash: Identifiable { let id = UUID(); let items: [DriveItem]; let chain: [DriveItem]; let words: String }

    enum Naming: Identifiable { case newFolder, rename(DriveItem)
        var id: String { switch self { case .newFolder: "new"; case .rename(let i): "r\(i.id)" } }
    }

    var body: some View {
        Group {
            if selecting {
                List(selection: $picked) { rows }.environment(\.editMode, .constant(.active))
            } else {
                List { rows }
            }
        }
        .hearthList()
        .accessibilityIdentifier("driveList")
        .navigationTitle(selecting ? String(localized: "\(picked.count) selected") : title)
        .titleWithInvites(title, enabled: folderId == nil && model.active?.invites != nil && !selecting)
        .navigationDestination(for: DriveItem.self) { DriveFolder(folderId: $0.id, title: $0.name) }
        .refreshable { await load() }
        .overlay { if loading && items.isEmpty { ProgressView() } }
        .task(id: tick) { await load() }
        .safeAreaInset(edge: .bottom) { if selecting { selectionBar } }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if selecting {
                    Button(picked.count == items.count && !items.isEmpty ? "Select none" : "Select all") {
                        picked = picked.count == items.count ? [] : Set(items.map(\.id))
                    }
                    .accessibilityIdentifier("driveSelectAll")
                    Button("Done") { selecting = false; picked = [] }.bold().accessibilityIdentifier("driveSelectDone")
                } else {
                    if !items.isEmpty && canTransfer {
                        Button("Select") { selecting = true; picked = [] }.accessibilityIdentifier("driveSelect")
                    }
                    addMenu
                }
            }
        }
        .photosPicker(isPresented: $showPhotos, selection: $photo, matching: .any(of: [.images, .videos]))
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { Task { for u in urls { await upload(securityScoped: u) } } }
        }
        .onChange(of: photo) { _, item in
            guard let item else { return }
            Task { await uploadPhoto(item); photo = nil }
        }
        .quickLookPreview($preview)
        .alert(namingTitle, isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Name", text: $nameText).accessibilityIdentifier("nameField")
            Button("Cancel", role: .cancel) { naming = nil }
            Button("OK") { let n = naming; naming = nil; Task { await applyName(n) } }.accessibilityIdentifier("nameOK")
        }
        .sheet(item: $sharing) { s in
            ActivityView(items: s.items).presentationDetents([.medium, .large]).ignoresSafeArea()
        }
        .sheet(item: $transfer) { t in
            let n = t.items.count
            FolderPicker(title: t.kind == .move ? String(localized: "Move \(n) item(s)") : String(localized: "Copy \(n) item(s)"),
                         actionLabel: t.kind == .move ? String(localized: "Move here") : String(localized: "Copy here"),
                         exclude: Set(t.items.filter(\.isDir).map(\.id))) { chain in
                await run(t.kind, t.items, to: chain)
            }
        }
        // a name taken there: keep both (the moved one takes "name (2)") or leave it
        .alert("A name is taken there", isPresented: Binding(get: { clash != nil }, set: { if !$0 { clash = nil } }), presenting: clash) { c in
            Button("Keep both") { Task { await run(.move, c.items, to: c.chain, rename: true) } }.accessibilityIdentifier("keepBothButton")
            Button("Cancel", role: .cancel) {}
        } message: { c in Text(c.words) }
        .alert("The suite refused", isPresented: Binding(get: { refusal != nil }, set: { if !$0 { refusal = nil } }), presenting: refusal) { _ in
            Button("OK", role: .cancel) {}
        } message: { r in Text(r) }
    }

    private var canTransfer: Bool { model.index.hasDriveCopy || model.index.driveMoveById }

    private var addMenu: some View {
        Menu {
            Button { showPhotos = true } label: { Label("Upload a photo", systemImage: "photo") }
            Button { importing = true } label: { Label("Upload a file", systemImage: "doc.badge.plus") }
            Button { nameText = ""; naming = .newFolder } label: { Label("New folder", systemImage: "folder.badge.plus") }
                .accessibilityIdentifier("newFolderButton")
        } label: { Image(systemName: "plus") }
        .accessibilityLabel("Add")
        .accessibilityIdentifier("driveAddMenu")
    }

    /// The selection's actions, over the tab bar.
    private var selectionBar: some View {
        let chosen = sorted.filter { picked.contains($0.id) }
        return HStack {
            if model.index.driveMoveById {
                barButton("Move to", "folder", id: "driveBulkMove") { transfer = Transfer(kind: .move, items: chosen) }
            }
            if model.index.hasDriveCopy {
                barButton("Copy to", "doc.on.doc", id: "driveBulkCopy") { transfer = Transfer(kind: .copy, items: chosen) }
            }
            barButton("Trash", "trash", id: "driveBulkTrash") { Task { for i in chosen { await trash(i) }; selecting = false; picked = [] } }
        }
        .disabled(chosen.isEmpty)
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(.bar)
    }

    private func barButton(_ t: LocalizedStringKey, _ icon: String, id: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) {
            VStack(spacing: 3) { Image(systemName: icon).font(.title3); Text(t).font(.caption) }.frame(maxWidth: .infinity)
        }
        .accessibilityIdentifier(id)
    }

    @ViewBuilder private var rows: some View {
            if updated != nil || error != nil {
                VStack(alignment: .leading, spacing: 4) {
                    CacheAgeLine(updated: updated, offline: error != nil)
                    if let error { ErrorLine(message: error) }
                }
                .listRowBackground(Color.clear)
            }
            if let busy {
                HStack { ProgressView(value: progress); Text(busy).font(.footnote) }.hearthRow()
            }
            if let notice {
                HStack(alignment: .top) {
                    Text(notice).font(.footnote).accessibilityIdentifier("driveNotice")
                    Spacer()
                    Button { self.notice = nil } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.borderless).foregroundStyle(Theme.secondaryText).accessibilityLabel("Dismiss")
                }
                .hearthRow()
            }
            if items.isEmpty && !loading && error == nil {
                EmptyState(systemImage: "folder", text: "This folder is empty").listRowBackground(Color.clear)
            }
            ForEach(sorted) { item in
                Group {
                    if selecting {
                        DriveRow(item: item)
                    } else if item.isDir {
                        NavigationLink(value: item) { DriveRow(item: item) }
                    } else {
                        Button { Task { await open(item) } } label: { DriveRow(item: item) }.foregroundStyle(.primary)
                    }
                }
                .tag(item.id)
                .hearthRow()
                .accessibilityIdentifier("drive-\(item.name)")
                .contextMenu { menu(item) }
                .swipeActions {
                    Button(role: .destructive) { Task { await trash(item) } } label: { Label("Trash", systemImage: "trash") }
                    Button { nameText = item.name; naming = .rename(item) } label: { Label("Rename", systemImage: "pencil") }.tint(Theme.accent)
                }
                .swipeActions(edge: .leading) {
                    Button { Task { await share(item) } } label: { Label("Share", systemImage: "square.and.arrow.up") }.tint(.blue)
                    if model.index.driveMoveById {
                        Button { transfer = Transfer(kind: .move, items: [item]) } label: { Label("Move to…", systemImage: "folder") }.tint(.indigo)
                    }
                    if model.index.hasDriveCopy {
                        Button { transfer = Transfer(kind: .copy, items: [item]) } label: { Label("Copy to…", systemImage: "doc.on.doc") }.tint(.teal)
                    }
                }
            }
    }

    private var namingTitle: String {
        switch naming { case .newFolder: String(localized: "New folder"); case .rename: String(localized: "Rename"); case nil: "" }
    }

    private var sorted: [DriveItem] {
        items.sorted { ($0.isDir ? 0 : 1, $0.name.localizedLowercase) < ($1.isDir ? 0 : 1, $1.name.localizedLowercase) }
    }

    @ViewBuilder private func menu(_ item: DriveItem) -> some View {
        if !item.isDir {
            Button { Task { await open(item) } } label: { Label("Open", systemImage: "eye") }
            Button { Task { await save(item) } } label: { Label("Save to Downloads", systemImage: "arrow.down.circle") }
        }
        Button { Task { await share(item) } } label: { Label("Share a link…", systemImage: "link") }
            .accessibilityIdentifier("shareLinkButton")
        if !item.isDir {
            Button { Task { await sendCopy(item) } } label: { Label("Send a copy…", systemImage: "square.and.arrow.up") }
        }
        if model.index.driveMoveById {
            Button { transfer = Transfer(kind: .move, items: [item]) } label: { Label("Move to…", systemImage: "folder") }
                .accessibilityIdentifier("driveMoveTo")
        }
        if model.index.hasDriveCopy {
            Button { transfer = Transfer(kind: .copy, items: [item]) } label: { Label("Copy to…", systemImage: "doc.on.doc") }
                .accessibilityIdentifier("driveCopyTo")
        }
        Button { nameText = item.name; naming = .rename(item) } label: { Label("Rename", systemImage: "pencil") }
        Button { selecting = true; picked = [item.id] } label: { Label("Select", systemImage: "checkmark.circle") }
        Button(role: .destructive) { Task { await trash(item) } } label: { Label("Trash", systemImage: "trash") }
    }

    /// Copy or move into the folder of `chain`: the suite's notice, each item that did not go said; a move refused for
    /// a name taken asks "Keep both"; a copy over the quota (507) or too big (413) is refused in the suite's words.
    fileprivate func run(_ kind: Kind, _ list: [DriveItem], to chain: [DriveItem], rename: Bool = false) async {
        guard let api = model.api, !list.isEmpty else { return }
        let toId = chain.last?.id
        let ids = list.map(\.id)
        busy = kind == .copy ? String(localized: "Copying") : String(localized: "Moving"); progress = nil
        defer { busy = nil }
        do {
            let r = kind == .copy ? try await api.driveCopy(ids: ids, toId: toId) : try await api.driveMove(ids: ids, toId: toId, rename: rename)
            let clashed = (r.failed ?? []).filter { DriveCopyMoveResult.isNameClash($0.why) }.compactMap(\.name)
            if kind == .move && !rename && !clashed.isEmpty {
                clash = Clash(items: list.filter { clashed.contains($0.name) }, chain: chain, words: r.words)
            } else {
                notice = r.words.isEmpty ? nil : r.words
            }
            selecting = false; picked = []
            tick += 1
        } catch let e as APIError where kind == .move && !rename && e.status == 409 && DriveCopyMoveResult.isNameClash(e.message) {
            clash = Clash(items: list, chain: chain, words: e.message)
        } catch {
            refusal = shownMessage(error)
        }
    }

    private func load() async {
        let key = Cache.driveKey(folderId)
        if items.isEmpty, let cached = model.cache.get(key, as: DriveListing.self) { items = cached.value.items; updated = cached.updated }
        guard let api = model.api else { return }
        loading = true
        defer { loading = false }
        do {
            let listing = try await api.driveList(id: folderId)
            items = listing.items; updated = Date(); error = nil
            model.cache.put(key, listing)
        } catch { self.error = shownMessage(error) }
    }

    private func download(_ item: DriveItem) async -> URL? {
        guard let api = model.api else { return nil }
        busy = String(localized: "Downloading \(item.name)"); progress = nil
        defer { busy = nil }
        let dest = Files.downloads.appendingPathComponent(Files.safeName(item.name))
        do { _ = try await api.driveDownload(id: item.id, to: dest); return dest }
        catch { self.error = shownMessage(error); return nil }
    }

    private func open(_ item: DriveItem) async { if let u = await download(item) { preview = u } }
    private func save(_ item: DriveItem) async { _ = await download(item) }

    private func uploadPhoto(_ item: PhotosPickerItem) async {
        guard let data = try? await item.loadTransferable(type: Data.self) else { error = String(localized: "That photo could not be read"); return }
        let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
        let name = "Photo \(Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false).dateTimeSeparator(.space).timeSeparator(.omitted))).\(ext)"
        let u = FileManager.default.temporaryDirectory.appendingPathComponent(Files.safeName(name))
        do { try data.write(to: u) } catch { self.error = error.localizedDescription; return }
        await upload(file: u, name: Files.safeName(name))
        try? FileManager.default.removeItem(at: u)
    }

    private func upload(securityScoped u: URL) async {
        let ok = u.startAccessingSecurityScopedResource()
        defer { if ok { u.stopAccessingSecurityScopedResource() } }
        await upload(file: u, name: u.lastPathComponent)
    }

    /// One request up to 64 MB; above it, in parts when the suite lists the chunked abilities.
    private func upload(file: URL, name: String) async {
        guard let api = model.api else { return }
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0
        busy = String(localized: "Uploading \(name)"); progress = nil
        defer { busy = nil; progress = nil }
        do {
            // a name already in the folder: the suite gives the new file the next free name ("a (2).jpg"), nothing is
            // replaced (hearthd 0.124.0 `on_conflict=rename`); an older suite replaces it, as before
            var final: String?
            if size > singleUploadLimit {
                guard model.index.hasChunkedUploads else {
                    throw APIError(status: 413, message: String(localized: "\(name) is over 64 MB and this suite takes no uploads in parts"))
                }
                let rename = model.index.chunkedUploadTakesOnConflict
                let item = try await ChunkedUploader(api: api).upload(file: file, name: name, parent: folderId, onConflict: rename ? "rename" : nil) { p in
                    Task { @MainActor in progress = p }
                }
                if rename && item.wasRenamed { final = item.name }
            } else {
                let rename = model.index.uploadTakesOnConflict
                let r = try await api.driveUpload(parent: folderId, name: name, mimeType: Files.mimeType(for: file), file: file, onConflict: rename ? "rename" : nil)
                if rename, let it = r.items?.first, it.wasRenamed { final = it.name }
            }
            if let final { notice = String(localized: "\(name) was there already: uploaded as \(final).") }
            tick += 1
        } catch { self.error = shownMessage(error) }
    }

    private func applyName(_ n: Naming?) async {
        guard let api = model.api, let n else { return }
        let name = nameText.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        do {
            switch n {
            case .newFolder: _ = try await api.driveMkdir(parent: folderId, name: name)
            case .rename(let item): _ = try await api.driveRename(id: item.id, name: name)
            }
            tick += 1
        } catch { self.error = shownMessage(error) }
    }

    private func trash(_ item: DriveItem) async {
        guard let api = model.api else { return }
        do { _ = try await api.driveDelete(id: item.id); items.removeAll { $0.id == item.id } }
        catch { self.error = shownMessage(error) }
    }

    /// drive-share: a public link (7 days), handed to iOS's share sheet; the suite's notice says for how long.
    private func share(_ item: DriveItem) async {
        guard let api = model.api else { return }
        busy = String(localized: "Making a link to \(item.name)"); progress = nil
        defer { busy = nil }
        do {
            let r = try await api.driveShare(id: item.id)
            guard let s = r.url, let url = URL(string: s) else { self.error = r.notice ?? String(localized: "The suite made no link."); return }
            sharing = Shareable(items: [url])
        } catch { self.error = shownMessage(error) }
    }

    /// The file itself, downloaded, to iOS's share sheet (Messages, Mail, AirDrop, Save to Files).
    private func sendCopy(_ item: DriveItem) async {
        if let u = await download(item) { sharing = Shareable(items: [u]) }
    }
}

struct DriveRow: View {
    let item: DriveItem
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.title2).foregroundStyle(item.isDir ? Theme.tint : Theme.secondaryText).frame(width: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).lineLimit(1)
                Text(item.isDir ? HearthDate.short(item.modified) : "\(Bytes.format(item.size)) · \(HearthDate.short(item.modified))")
                    .font(.caption).foregroundStyle(Theme.secondaryText)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
    private var icon: String {
        if item.isDir { return "folder.fill" }
        switch item.kind {
        case "image": return "photo"
        case "video": return "film"
        case "pdf": return "doc.richtext"
        case "text": return "doc.text"
        default: return "doc"
        }
    }
}
