import SwiftUI
import HearthAPI
import HearthCache

/// Notes: a searchable list | the note (Markdown) with Edit; a new note. A split view on an iPad.
struct NotesRoot: View {
    @Environment(AppModel.self) private var model
    @State private var notes: [Note] = []
    @State private var selection: Int64?
    @State private var updated: Date?
    @State private var error: String?
    @State private var query = ""
    @State private var editing: NoteEdit?
    @State private var tick = 0

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                if updated != nil || error != nil {
                    VStack(alignment: .leading, spacing: 4) {
                        CacheAgeLine(updated: updated, offline: error != nil)
                        if let error { ErrorLine(message: error) }
                    }
                    .listRowBackground(Color.clear)
                }
                if notes.isEmpty && error == nil {
                    EmptyState(systemImage: "note.text", text: query.isEmpty ? "No notes yet" : "Nothing found").listRowBackground(Color.clear)
                }
                ForEach(notes) { n in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            if n.pinned?.wrappedValue == true { Image(systemName: "pin.fill").font(.caption).foregroundStyle(Theme.tint) }
                            Text(n.title?.isEmpty == false ? n.title! : String(localized: "(untitled)")).font(.body.weight(.semibold)).lineLimit(1)
                        }
                        if let p = n.preview, !p.isEmpty { Text(p).font(.subheadline).foregroundStyle(Theme.secondaryText).lineLimit(2) }
                        Text(HearthDate.short(n.updatedAt)).font(.caption).foregroundStyle(Theme.secondaryText)
                    }
                    .padding(.vertical, 3)
                    .tag(n.noteId)
                    .hearthRow()
                    .accessibilityIdentifier("note-\(n.title ?? "")")
                }
            }
            .hearthList()
            .accessibilityIdentifier("notesList")
            .navigationTitle("Notes")
            .titleWithInvites(String(localized: "Notes"), enabled: model.active?.invites != nil)
            .searchable(text: $query, prompt: "Search notes")
            .onSubmit(of: .search) { tick += 1 }
            .onChange(of: query) { _, q in if q.isEmpty { tick += 1 } }
            .refreshable { await load() }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { editing = NoteEdit(id: nil, revision: 0, title: "", body: "") } label: { Image(systemName: "square.and.pencil") }
                        .accessibilityLabel("New note")
                        .accessibilityIdentifier("newNoteButton")
                }
            }
            .task(id: "\(tick)-\(model.refreshTick)") { await load() }
        } detail: {
            if let selection {
                NoteDetail(id: selection, editing: $editing).id(selection)
            } else {
                EmptyState(systemImage: "note.text", text: "No note selected")
            }
        }
        .tint(Theme.tint)
        .sheet(item: $editing, onDismiss: { tick += 1 }) { NoteEditor(edit: $0) }
        // "Add to Notes and edit" (the mail list's long press): this tab chosen with the new note, open in the editor
        .onChange(of: model.notesRoute, initial: true) { _, r in
            guard let r else { return }
            model.notesRoute = nil
            if !notes.contains(where: { $0.noteId == r.note.noteId }) { notes.insert(r.note, at: 0) }
            selection = r.note.noteId
            if r.edit {
                let n = r.note
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(450))
                    editing = NoteEdit(id: n.noteId, revision: n.revision ?? 0, title: n.title ?? "", body: n.body ?? "")
                }
            }
        }
    }

    private func load() async {
        if notes.isEmpty, query.isEmpty, let c = model.cache.get(Cache.notesKey, as: [Note].self) { notes = c.value; updated = c.updated }
        guard let api = model.api else { return }
        do {
            let fresh = try await api.notesList(q: query.isEmpty ? nil : query)
            notes = fresh; error = nil
            if query.isEmpty { updated = Date(); model.cache.put(Cache.notesKey, fresh) }
        } catch { self.error = shownMessage(error) }
    }
}

struct NoteEdit: Identifiable, Hashable {
    var id: Int64?
    var revision: Int64
    var title: String
    var body: String
    var sheetId: String { "\(id ?? -1)-\(revision)" }
}
extension NoteEdit { var identity: String { sheetId } }

struct NoteDetail: View {
    @Environment(AppModel.self) private var model
    let id: Int64
    @Binding var editing: NoteEdit?
    @State private var note: Note?
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let error { ErrorLine(message: error) }
                if let n = note {
                    Text(n.title ?? "").font(.title.bold()).accessibilityIdentifier("noteTitle")
                    Text("Updated \(HearthDate.long(n.updatedAt))").font(.caption).foregroundStyle(Theme.secondaryText)
                    Markdown(text: n.body ?? "")
                        .accessibilityIdentifier("noteBody")
                } else if error == nil {
                    ProgressView()
                }
            }
            .padding()
            .frame(maxWidth: 820, alignment: .leading)
        }
        .background(Theme.background)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let n = note {
                // the suite's API has no share link for a note (no notes-share ability): the note's text goes to
                // iOS's share sheet as it is
                ToolbarItem(placement: .primaryAction) {
                    ShareLink(item: NoteText.shareable(title: n.title, body: n.body), subject: Text(n.title ?? "")) {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .accessibilityLabel("Share")
                    .accessibilityIdentifier("shareNoteButton")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Edit") { editing = NoteEdit(id: n.noteId, revision: n.revision ?? 0, title: n.title ?? "", body: n.body ?? "") }
                        .accessibilityIdentifier("editNoteButton")
                }
            }
        }
        .task(id: editing == nil) { if editing == nil { await load() } }
    }

    private func load() async {
        let key = Cache.noteKey(id)
        if note == nil, let c = model.cache.get(key, as: Note.self) { note = c.value }
        guard let api = model.api else { return }
        do { let n = try await api.noteGet(id: id); note = n; error = nil; model.cache.put(key, n) }
        catch { self.error = shownMessage(error) }
    }
}

/// Markdown, block by block: headings, lists and quotes by line, inline styles and links by AttributedString.
struct Markdown: View {
    let text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(text.components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                lineView(line)
            }
        }
        .textSelection(.enabled)
    }

    @ViewBuilder private func lineView(_ line: String) -> some View {
        let t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("### ") { inline(String(t.dropFirst(4))).font(.title3.bold()) }
        else if t.hasPrefix("## ") { inline(String(t.dropFirst(3))).font(.title2.bold()) }
        else if t.hasPrefix("# ") { inline(String(t.dropFirst(2))).font(.title.bold()) }
        else if t.hasPrefix("- ") || t.hasPrefix("* ") { HStack(alignment: .firstTextBaseline) { Text("•"); inline(String(t.dropFirst(2))) } }
        else if t.hasPrefix("> ") { inline(String(t.dropFirst(2))).foregroundStyle(Theme.secondaryText).padding(.leading, 10).overlay(alignment: .leading) { Rectangle().fill(Theme.accent).frame(width: 3) } }
        else if t.isEmpty { Spacer().frame(height: 2) }
        else { inline(line) }
    }

    private func inline(_ s: String) -> Text {
        if let a = try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) { return Text(a) }
        return Text(s)
    }
}

struct NoteEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var edit: NoteEdit
    @State private var error: String?
    @State private var saving = false
    @FocusState private var bodyFocused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                TextField("Title", text: $edit.title)
                    .font(.title2.bold())
                    .padding()
                    .accessibilityIdentifier("noteTitleField")
                Divider()
                // the editor fills what the keyboard leaves (SwiftUI's keyboard safe area: nothing here ignores it),
                // and scrolls the line being typed into view; a drag down or Done puts the keyboard away
                TextEditor(text: $edit.body)
                    .font(.body.monospaced())
                    .scrollContentBackground(.hidden)
                    .scrollDismissesKeyboard(.interactively)
                    .focused($bodyFocused)
                    .padding(.horizontal)
                    .accessibilityLabel("Note text (Markdown)")
                    .accessibilityIdentifier("noteBodyEditor")
                if let error { ErrorLine(message: error).padding() }
            }
            .background(Theme.background)
            .navigationTitle(edit.id == nil ? "New note" : "Edit note")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { bodyFocused = false }.accessibilityIdentifier("keyboardDone")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save() } }.disabled(saving).accessibilityIdentifier("saveNoteButton")
                }
            }
        }
    }

    /// notes-update carries the revision it read: a note changed meanwhile is the API's 409 sentence, shown as it is.
    private func save() async {
        guard let api = model.api else { return }
        saving = true
        defer { saving = false }
        do {
            if let id = edit.id {
                _ = try await api.noteUpdate(id: id, revision: edit.revision, title: edit.title, body: edit.body)
            } else {
                _ = try await api.noteCreate(title: edit.title, body: edit.body)
            }
            dismiss()
        } catch { self.error = shownMessage(error) }
    }
}

enum NoteText {
    /// A note as text for the share sheet: the title as a heading line, then the body as written.
    static func shareable(title: String?, body: String?) -> String {
        let t = (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let b = body ?? ""
        return t.isEmpty ? b : "\(t)\n\n\(b)"
    }
}
