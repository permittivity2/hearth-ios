import SwiftUI
import PhotosUI
import QuickLook
import UniformTypeIdentifiers
import HearthAPI
import HearthCache

struct DriveRoot: View {
    var body: some View {
        NavigationStack {
            DriveFolder(folderId: nil, title: String(localized: "Drive"))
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

    enum Naming: Identifiable { case newFolder, rename(DriveItem)
        var id: String { switch self { case .newFolder: "new"; case .rename(let i): "r\(i.id)" } }
    }

    var body: some View {
        List {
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
            if items.isEmpty && !loading && error == nil {
                EmptyState(systemImage: "folder", text: "This folder is empty").listRowBackground(Color.clear)
            }
            ForEach(sorted) { item in
                Group {
                    if item.isDir {
                        NavigationLink(value: item) { DriveRow(item: item) }
                    } else {
                        Button { Task { await open(item) } } label: { DriveRow(item: item) }.foregroundStyle(.primary)
                    }
                }
                .hearthRow()
                .accessibilityIdentifier("drive-\(item.name)")
                .contextMenu { menu(item) }
                .swipeActions {
                    Button(role: .destructive) { Task { await trash(item) } } label: { Label("Trash", systemImage: "trash") }
                    Button { nameText = item.name; naming = .rename(item) } label: { Label("Rename", systemImage: "pencil") }.tint(Theme.accent)
                }
                .swipeActions(edge: .leading) {
                    Button { Task { await share(item) } } label: { Label("Share", systemImage: "square.and.arrow.up") }.tint(.blue)
                }
            }
        }
        .hearthList()
        .accessibilityIdentifier("driveList")
        .navigationTitle(title)
        .titleWithInvites(title, enabled: folderId == nil && model.active?.invites != nil)
        .navigationDestination(for: DriveItem.self) { DriveFolder(folderId: $0.id, title: $0.name) }
        .refreshable { await load() }
        .overlay { if loading && items.isEmpty { ProgressView() } }
        .task(id: tick) { await load() }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button { showPhotos = true } label: { Label("Upload a photo", systemImage: "photo") }
                    Button { importing = true } label: { Label("Upload a file", systemImage: "doc.badge.plus") }
                    Button { nameText = ""; naming = .newFolder } label: { Label("New folder", systemImage: "folder.badge.plus") }
                        .accessibilityIdentifier("newFolderButton")
                } label: { Image(systemName: "plus") }
                .accessibilityLabel("Add")
                .accessibilityIdentifier("driveAddMenu")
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
        Button { nameText = item.name; naming = .rename(item) } label: { Label("Rename", systemImage: "pencil") }
        Button(role: .destructive) { Task { await trash(item) } } label: { Label("Trash", systemImage: "trash") }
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
            if size > singleUploadLimit {
                guard model.index.hasChunkedUploads else {
                    throw APIError(status: 413, message: String(localized: "\(name) is over 64 MB and this suite takes no uploads in parts"))
                }
                _ = try await ChunkedUploader(api: api).upload(file: file, name: name, parent: folderId) { p in
                    Task { @MainActor in progress = p }
                }
            } else {
                _ = try await api.driveUpload(parent: folderId, name: name, mimeType: Files.mimeType(for: file), file: file)
            }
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
