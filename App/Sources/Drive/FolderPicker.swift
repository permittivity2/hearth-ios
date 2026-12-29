import SwiftUI
import HearthAPI
import HearthCache

/// A folder of the drive picked by walking down to it (0.8.0): the folders of each level, "New folder" there, and the
/// action at the bottom ("Move here", "Copy here", "Use this folder") for the folder on screen. `exclude`: items that
/// cannot be a target (a folder being moved cannot go into itself) -- shown, not opened.
struct FolderPicker: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let actionLabel: String
    var exclude: Set<Int64> = []
    var start: [DriveItem] = []
    /// The chain of the folder picked ([] the top); the sheet closes after it.
    let onPick: ([DriveItem]) async -> Void
    @State private var path: [DriveItem] = []
    @State private var started = false
    @State private var busy = false

    var body: some View {
        NavigationStack(path: $path) {
            FolderPickerLevel(chain: [], exclude: exclude)
                .navigationTitle(title)
                .navigationDestination(for: DriveItem.self) { item in
                    let i = path.firstIndex(of: item) ?? (path.count - 1)
                    FolderPickerLevel(chain: Array(path.prefix(i + 1)), exclude: exclude)
                        .navigationTitle(item.name)
                }
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.accessibilityIdentifier("folderPickerCancel") } }
        }
        // the action for the folder on screen: one bar under the stack (the levels behind it are not asked)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 6) {
                Text(path.isEmpty ? String(localized: "Into: Drive (the top)") : String(localized: "Into: \(path.map(\.name).joined(separator: " / "))"))
                    .font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(1).truncationMode(.head)
                    .accessibilityIdentifier("folderPickerInto")
                Button {
                    busy = true
                    let chain = path
                    Task { await pick(chain); busy = false }
                } label: {
                    Text(actionLabel).bold().frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.tint)
                .disabled(busy)
                .accessibilityIdentifier("folderPickerAction")
            }
            .padding(.horizontal).padding(.vertical, 10)
            .background(.bar)
        }
        .onAppear { if !started { started = true; path = start } }
    }

    private func pick(_ chain: [DriveItem]) async {
        await onPick(chain)
        dismiss()
    }
}

private struct FolderPickerLevel: View {
    @Environment(AppModel.self) private var model
    let chain: [DriveItem]
    let exclude: Set<Int64>
    @State private var folders: [DriveItem] = []
    @State private var error: String?
    @State private var loading = true
    @State private var naming = false
    @State private var name = ""

    private var folderId: Int64? { chain.last?.id }

    var body: some View {
        List {
            if let error { ErrorLine(message: error).listRowBackground(Color.clear) }
            if folders.isEmpty && !loading && error == nil {
                Text("No folders here").font(.footnote).foregroundStyle(Theme.secondaryText).listRowBackground(Color.clear)
            }
            ForEach(folders) { f in
                if exclude.contains(f.id) {
                    Label(f.name, systemImage: "folder").foregroundStyle(Theme.secondaryText).hearthRow()
                } else {
                    NavigationLink(value: f) { Label(f.name, systemImage: "folder.fill") }
                        .hearthRow()
                        .accessibilityIdentifier("pickFolder-\(f.name)")
                }
            }
        }
        .hearthList()
        .overlay { if loading && folders.isEmpty { ProgressView() } }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { name = ""; naming = true } label: { Image(systemName: "folder.badge.plus") }
                    .accessibilityLabel("New folder")
                    .accessibilityIdentifier("folderPickerNew")
            }
        }
        .alert("New folder", isPresented: $naming) {
            TextField("Name", text: $name).accessibilityIdentifier("folderPickerName")
            Button("Cancel", role: .cancel) {}
            Button("Make") { Task { await make() } }.accessibilityIdentifier("folderPickerMake")
        }
        .task { await load() }
    }

    private func load() async {
        if folders.isEmpty, let c = model.cache.get(Cache.driveKey(folderId), as: DriveListing.self) {
            folders = c.value.items.filter(\.isDir).sorted { $0.name.localizedLowercase < $1.name.localizedLowercase }
        }
        guard let api = model.api else { loading = false; return }
        defer { loading = false }
        do {
            let l = try await api.driveList(id: folderId)
            folders = l.items.filter(\.isDir).sorted { $0.name.localizedLowercase < $1.name.localizedLowercase }
            error = nil
        } catch { self.error = shownMessage(error) }
    }

    private func make() async {
        guard let api = model.api else { return }
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        do { _ = try await api.driveMkdir(parent: folderId, name: n); await load() }
        catch { self.error = shownMessage(error) }
    }
}
