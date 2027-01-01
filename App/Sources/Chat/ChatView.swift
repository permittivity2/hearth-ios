import SwiftUI
import HearthAPI
import HearthChat
import HearthChatKit

/// Where the Chat tab's stack goes.
enum ChatRoute: Hashable {
    case thread(String)
    case info(String)
    case verify(String)
    case settings
    case alpha
}

/// The Chat tab: Hearth Chat, end-to-end encrypted (hearth-chat-core). The alpha notice on every screen; first use
/// (the Hearth passcode), the lock, the conversations and Requests, a thread, a new chat by exact address, groups,
/// safety numbers, settings. A realm whose index lists no chat relay shows the one line it always did.
struct ChatView: View {
    @Environment(AppModel.self) private var model
    static let comingWords = "Coming end of Q1 2027 or before"

    var body: some View {
        @Bindable var m = model
        NavigationStack(path: $m.chatPath) {
            Group {
                if let chat = model.chatModel() { ChatHome(chat: chat) } else { ChatUnavailable(words: Self.comingWords) }
            }
            .navigationTitle("Chat")
            .navigationBarTitleDisplayMode(.inline)
            .titleWithInvites(String(localized: "Chat"), enabled: model.active?.invites != nil)
            .navigationDestination(for: ChatRoute.self) { route in
                if let chat = model.chatModel() { ChatDestination(chat: chat, route: route) }
            }
        }
        .background(MoreBarHider().frame(width: 0, height: 0))
        .chatShield()
    }
}

struct ChatDestination: View {
    let chat: ChatModel
    let route: ChatRoute
    var body: some View {
        Group {
            switch route {
            case .thread(let gid): ChatThreadView(chat: chat, gid: gid)
            case .info(let gid): ChatInfoView(chat: chat, gid: gid)
            case .verify(let a): ChatVerifyView(chat: chat, address: a)
            case .settings: ChatSettingsView(chat: chat)
            case .alpha: AlphaPageView()
            }
        }
        // a pushed screen of a locked chat shows nothing of it
        .overlay { if chat.phase != .open && route != .alpha { ChatLockedCover() } }
    }
}

struct ChatLockedCover: View {
    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            VStack(spacing: 10) {
                Image(systemName: "lock.fill").font(.system(size: 36)).foregroundStyle(Theme.tint)
                Text("Chat is locked. Go back to unlock it.").foregroundStyle(Theme.secondaryText)
            }
        }
    }
}

struct ChatUnavailable: View {
    let words: String
    var body: some View {
        VStack {
            Spacer()
            Text(words)
                .font(.title3)
                .foregroundStyle(Theme.secondaryText)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
                .accessibilityIdentifier("chatComing")
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background)
    }
}

/// The alpha notice: the core's sentence (the same constant as the web client's and hearth-cli's), and its page.
struct AlphaBanner: View {
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(alphaNotice()).font(.footnote).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("chatAlpha")
                NavigationLink(value: ChatRoute.alpha) { Text(alphaLink()).font(.footnote.weight(.semibold)) }
                    .accessibilityIdentifier("chatAlphaLink")
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(Color.orange.opacity(0.14))
        .accessibilityElement(children: .contain)
    }
}

struct AlphaPageView: View {
    var body: some View {
        List {
            Section { Text(AlphaPage.intro) }
            Section(AlphaPage.risksHeading) { ForEach(AlphaPage.risks, id: \.self) { Text($0) } }
            Section(AlphaPage.factsHeading) { ForEach(AlphaPage.facts, id: \.self) { Text($0) } }
        }
        .hearthList()
        .navigationTitle(AlphaPage.title)
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("alphaPage")
    }
}

/// The tab's first screen by the phase: unavailable, first use, the lock, or the conversations.
struct ChatHome: View {
    @Environment(AppModel.self) private var model
    let chat: ChatModel

    var body: some View {
        VStack(spacing: 0) {
            if case .unavailable = chat.phase {} else { AlphaBanner() }
            if let f = chat.flash {
                HStack {
                    Text(f).font(.footnote).accessibilityIdentifier("chatFlash")
                    Spacer()
                    Button { chat.flash = nil } label: { Image(systemName: "xmark") }.accessibilityLabel("Close")
                }
                .padding(.horizontal, 14).padding(.vertical, 6)
                .background(Theme.cardRaised)
            }
            switch chat.phase {
            case .loading:
                Spacer(); ProgressView(); Spacer()
            case .unavailable(let w):
                ChatUnavailable(words: w)
            case .reset:
                ChatResetView(chat: chat)
            case .setup(let check):
                ChatSetupView(chat: chat, check: check)
            case .needsCode(let reason):
                ChatCodeView(chat: chat, reason: reason)
            case .tampered:
                VStack(spacing: 14) {
                    Image(systemName: "exclamationmark.octagon").font(.system(size: 40)).foregroundStyle(Theme.danger)
                    Text("Chat on this phone was changed outside the app").font(.title3.bold()).multilineTextAlignment(.center).accessibilityIdentifier("chatTampered")
                    Text("The chat store on this phone does not match what the app wrote last (an older copy was put back, or the file was edited), so it is not opened. Nothing was counted as a wrong passcode. You can set chat up again: you start with no history here, and the people you chat with see your safety number change.")
                        .multilineTextAlignment(.center).foregroundStyle(Theme.secondaryText)
                    Button("Set chat up again") { Task { await chat.dropUnreadable() } }
                        .buttonStyle(.borderedProminent).tint(Theme.accent)
                        .accessibilityIdentifier("chatSetUpAgainTampered")
                }
                .padding(24)
                Spacer()
            case .unreadable:
                VStack(spacing: 14) {
                    Image(systemName: "key.slash").font(.system(size: 40)).foregroundStyle(Theme.danger)
                    Text("Chat on this phone cannot be opened").font(.title3.bold()).accessibilityIdentifier("chatUnreadable")
                    Text("This phone\u{2019}s key for chat is gone (the app was restored from a backup, or the Keychain was reset), so the messages stored here cannot be read with any passcode. Nothing was counted as a wrong passcode. You can set chat up again: you start with no history here, and the people you chat with see your safety number change.")
                        .multilineTextAlignment(.center).foregroundStyle(Theme.secondaryText)
                    Button("Set chat up again") { Task { await chat.dropUnreadable() } }
                        .buttonStyle(.borderedProminent).tint(Theme.accent)
                        .accessibilityIdentifier("chatSetUpAgain")
                }
                .padding(24)
                Spacer()
            case .locked:
                ChatUnlockView(chat: chat)
            case .open:
                if chat.justSetUp { ChatReadyView(chat: chat) } else { ChatListView(chat: chat) }
            case .removed(let w):
                VStack(spacing: 14) {
                    Text("This phone is no longer a chat device").font(.title3.bold())
                    Text(w).multilineTextAlignment(.center).foregroundStyle(Theme.secondaryText)
                    Button("Forget chat on this phone", role: .destructive) { Task { await chat.forget() } }
                        .accessibilityIdentifier("chatForgetRemoved")
                }
                .padding(24)
                Spacer()
            case .failed(let w):
                VStack(spacing: 14) {
                    ErrorLine(message: w)
                    Button("Try again") { Task { await chat.start(index: model.index) } }
                }
                .padding(24)
                Spacer()
            }
        }
        .background(Theme.background)
        .task(id: model.index.has("chat-changes")) { await chat.start(index: model.index) }
    }
}

/// The conversations (Chats | Requests), the search of this phone's messages, New chat, Settings, Lock now.
struct ChatListView: View {
    @Environment(AppModel.self) private var model
    let chat: ChatModel
    @State private var tab = 0
    @State private var showNew = false
    @State private var query = ""
    @State private var hits: [ChatSearchHit] = []

    var body: some View {
        let list = tab == 0 ? chat.chats : chat.requests
        List {
            Section {
                Picker("Show", selection: $tab) {
                    Text("Chats").tag(0)
                    Text(chat.requests.isEmpty ? "Requests" : "Requests (\(chat.requests.count))").tag(1)
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .accessibilityIdentifier("chatTabs")
            }
            if !query.isEmpty {
                Section("On this phone") {
                    if hits.isEmpty { Text("Nothing found on this phone.").foregroundStyle(Theme.secondaryText) }
                    ForEach(hits) { h in
                        NavigationLink(value: ChatRoute.thread(h.gid)) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(h.from ?? "").font(.caption).foregroundStyle(Theme.secondaryText)
                                Text(h.text).lineLimit(2)
                            }
                        }
                        .hearthRow()
                    }
                }
            } else {
                Section {
                    if list.isEmpty {
                        Text(tab == 1 ? "No message requests." : "No conversations yet. Start one with someone\u{2019}s address.")
                            .foregroundStyle(Theme.secondaryText)
                            .accessibilityIdentifier("chatEmpty")
                            .hearthRow()
                    }
                    ForEach(list) { c in
                        NavigationLink(value: ChatRoute.thread(c.gid)) { ConvRowView(row: c) }
                            .hearthRow()
                            .accessibilityIdentifier("conv-\(c.title)")
                    }
                }
            }
        }
        .hearthList()
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Search messages on this phone")
        .onChange(of: query) { _, q in Task { hits = await chat.engine.search(q) } }
        .refreshable { await chat.syncNow() }
        .accessibilityIdentifier("chatList")
        .safeAreaInset(edge: .bottom) { LiveLine(state: chat.live) }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { Task { await chat.lockNow() } } label: { Image(systemName: "lock") }
                    .accessibilityLabel("Lock now").accessibilityIdentifier("chatLockNow")
                NavigationLink(value: ChatRoute.settings) { Image(systemName: "gearshape") }
                    .accessibilityLabel("Chat settings").accessibilityIdentifier("chatSettings")
                Button { showNew = true } label: { Image(systemName: "square.and.pencil") }
                    .accessibilityLabel("New chat").accessibilityIdentifier("chatNew")
            }
        }
        .sheet(isPresented: $showNew) {
            ChatNewView(chat: chat) { gid in
                showNew = false
                model.chatPath = [.thread(gid)]
            }
            .chatShield()
        }
    }
}

struct LiveLine: View {
    let state: LivePolicy.State
    var body: some View {
        let words: String = switch state {
        case .live: String(localized: "Live")
        case .polling: String(localized: "Connected")
        case .connecting, .reconnecting: String(localized: "Reconnecting\u{2026}")
        case .offline: String(localized: "Offline")
        }
        HStack(spacing: 6) {
            Circle().fill(state == .live || state == .polling ? Color.green : state == .offline ? Color.gray : Color.orange).frame(width: 7, height: 7)
            Text(words).font(.caption2).foregroundStyle(Theme.secondaryText)
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity)
        .background(.bar)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("chatLive")
    }
}

struct ConvRowView: View {
    let row: ConvRow
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle().fill(Theme.accent.opacity(0.25)).frame(width: 40, height: 40)
                Image(systemName: row.group ? "person.3.fill" : "person.fill").foregroundStyle(Theme.tint)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(row.title).font(.body.weight(row.unread > 0 ? .bold : .regular)).lineLimit(1)
                    if row.changed { Image(systemName: "exclamationmark.shield").foregroundStyle(.orange).accessibilityLabel("Safety number changed") }
                    Spacer()
                    if row.lastTs > 0 {
                        Text(Date(timeIntervalSince1970: row.lastTs / 1000), format: .relative(presentation: .named))
                            .font(.caption).foregroundStyle(Theme.secondaryText)
                    }
                }
                HStack {
                    Text(previewWords).font(.subheadline).foregroundStyle(Theme.secondaryText).lineLimit(2)
                    Spacer()
                    if row.offer != nil {
                        Text("Choose a copy").font(.caption2.bold()).padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Color.orange.opacity(0.25), in: Capsule()).accessibilityIdentifier("offerBadge")
                    } else if row.request {
                        Text("Request").font(.caption2.bold()).padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Color.orange.opacity(0.25), in: Capsule()).accessibilityIdentifier("requestBadge")
                    } else if row.unread > 0 {
                        Text("\(row.unread)").font(.caption2.bold()).foregroundStyle(.white).padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Theme.accent, in: Capsule()).accessibilityLabel("\(row.unread) unread")
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }
    private var previewWords: String {
        if !row.active { return String(localized: "You are no longer in this conversation") }
        if !row.preview.isEmpty { return (row.previewMine ? String(localized: "You: ") : "") + row.preview }
        return row.request ? String(localized: "Wants to chat with you") : ""
    }
}

/// A new chat (one address) or a group (several, up to 50 people with you): exact addresses only, with suggestions
/// from the Hearth address book (`mail-recipients`, the realm's own); nobody can be browsed or searched by name.
struct ChatNewView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let chat: ChatModel
    let opened: (String) -> Void
    @State private var group = false
    @State private var text = ""
    @State private var name = ""
    @State private var busy = false
    @State private var error: String?
    @State private var suggestions: [MailRecipient] = []

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Kind", selection: $group) {
                        Text("Chat").tag(false)
                        Text("Group").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("chatNewKind")
                    Text(group ? "A group holds up to 50 people. Type each person\u{2019}s exact address, one per line." : "Type the exact address of someone on this realm. Nobody can be found by name or browsed: only their address finds them.")
                        .font(.footnote).foregroundStyle(Theme.secondaryText)
                }
                if group {
                    Section("Group name (optional; encrypted, the realm never sees it)") {
                        TextField("Name", text: $name).autocorrectionDisabled().accessibilityIdentifier("chatNewName")
                    }
                }
                Section(group ? "Addresses" : "Address") {
                    TextField("name@\(chat.baseDomain)", text: $text, axis: group ? .vertical : .horizontal)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textContentType(.emailAddress)
                        .lineLimit(group ? 6 : 1)
                        .accessibilityIdentifier("chatNewAddress")
                    ForEach(suggestions, id: \.address) { s in
                        Button {
                            choose(s.address)
                        } label: {
                            VStack(alignment: .leading) {
                                if let n = s.name, !n.isEmpty { Text(n) }
                                Text(s.address).font(.caption).foregroundStyle(Theme.secondaryText)
                            }
                        }
                        .accessibilityIdentifier("chatSuggest-\(s.address)")
                    }
                }
                if let error { Section { ErrorLine(message: error) } }
                Section {
                    Button(busy ? "Starting\u{2026}" : group ? "Start the group" : "Start the chat") { Task { await start() } }
                        .disabled(busy || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("chatNewGo")
                }
            }
            .navigationTitle(group ? "New group" : "New chat")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .task(id: text) { await suggest() }
        }
    }

    /// The suggestion replaces the address being typed (the last line of a group's list).
    private func choose(_ address: String) {
        if group {
            var lines = text.components(separatedBy: "\n")
            if lines.isEmpty { lines = [""] }
            lines[lines.count - 1] = address
            text = lines.joined(separator: "\n") + "\n"
        } else {
            text = address
        }
        suggestions = []
    }

    private func suggest() async {
        let token = text.components(separatedBy: CharacterSet(charactersIn: "\n,; ")).last?.trimmingCharacters(in: .whitespaces) ?? ""
        guard token.count >= 2, let ctx = model.active, ctx.index.hasMailRecipients else { suggestions = []; return }
        try? await Task.sleep(for: .milliseconds(150))
        guard !Task.isCancelled else { return }
        let me = chat.address
        let typed = Set(ChatRecords.clean(text, me: me).addresses)
        let found = (try? await ctx.api.mailRecipients(q: token, limit: 8))?.items ?? []
        suggestions = found.filter { ChatRecords.normalize($0.address) != me && !typed.contains(ChatRecords.normalize($0.address)) }
    }

    private func start() async {
        error = nil
        let (addresses, problem) = ChatRecords.clean(text, me: chat.address)
        if let problem { error = problem; return }
        if addresses.isEmpty { error = String(localized: "Type the address of the person to chat with."); return }
        if !group && addresses.count > 1 { error = String(localized: "A chat is with one person: choose Group for more."); return }
        if addresses.count + 1 > ChatRecords.maxPeople { error = String(localized: "A group holds 50 people, you included."); return }
        busy = true
        defer { busy = false }
        do {
            let gid = try await chat.engine.newConversation(addresses, name: group ? name : "")
            opened(gid)
        } catch {
            self.error = chatWords(error)
        }
    }
}

/// The second factor for a new chat identity (hearthd 0.144.0: `chat-identity-set` asks for a code when the account
/// has one): the code goes with the same identity, in that one request, never kept.
struct ChatCodeView: View {
    let chat: ChatModel
    let reason: String
    @State private var code = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                Text(RelayWords.codeWords(reason)).accessibilityIdentifier("chatCodeWords")
                TextField("Code", text: $code)
                    .textContentType(.oneTimeCode)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("chatCode")
                if let error { ErrorLine(message: error) }
                Button(busy ? "Checking\u{2026}" : "Confirm") { Task { await send() } }
                    .disabled(busy || code.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityIdentifier("chatCodeGo")
            } header: { Text("Confirm the new chat identity") } footer: {
                Text("Chat on this phone is set up; your new chat identity reaches the realm once the code is right. Until then the people you chat with still see your old one.")
            }
        }
        .hearthList()
    }

    private func send() async {
        busy = true; error = nil
        defer { busy = false }
        let c = code
        code = ""
        do { try await chat.publishWithCode(c) } catch { self.error = chatWords(error) }
    }
}
