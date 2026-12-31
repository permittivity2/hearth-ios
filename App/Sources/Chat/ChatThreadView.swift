import SwiftUI
import UniformTypeIdentifiers
import HearthChat
import HearthChatKit

/// One conversation: the bubbles with day separators, replies quoted, reactions under a message; the composer; a
/// request's Accept / Decline / Block; a warning when someone's safety number changed. The text is only ever on this
/// screen: a copy goes to the pasteboard only when the person chooses Copy (this phone only, gone after two minutes).
struct ChatThreadView: View {
    @Environment(AppModel.self) private var model
    let chat: ChatModel
    let gid: String
    @State private var snap: ThreadSnapshot?
    @State private var draft = ""
    @State private var replyTo: ThreadLine?
    @State private var error: String?
    @State private var confirmBlock = false
    @FocusState private var composing: Bool
    static let reactions = ["\u{1F44D}", "\u{2764}\u{FE0F}", "\u{1F602}", "\u{1F62E}", "\u{1F622}", "\u{1F64F}"]

    var body: some View {
        VStack(spacing: 0) {
            AlphaBanner()
            if let s = snap {
                banners(s)
                messages(s)
                if s.conv.active && !s.conv.request { composer }
            } else {
                Spacer(); ProgressView(); Spacer()
            }
        }
        .background(Theme.background)
        .navigationTitle(snap?.conv.title ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink(value: ChatRoute.info(gid)) { Image(systemName: "info.circle") }
                    .accessibilityLabel("About this conversation").accessibilityIdentifier("chatInfo")
            }
        }
        .task(id: chat.tick) { snap = await chat.engine.thread(gid) }
        .onAppear { Task { await chat.engine.view(gid); await chat.refresh() } }
        .onDisappear { Task { await chat.engine.view(nil) } }
        .confirmationDialog("Block them?", isPresented: $confirmBlock, titleVisibility: .visible) {
            Button("Block", role: .destructive) { Task { await answer(.block) } }
        } message: {
            Text("They cannot start a chat with you again, and this request goes.")
        }
    }

    @ViewBuilder private func banners(_ s: ThreadSnapshot) -> some View {
        if s.conv.request {
            VStack(alignment: .leading, spacing: 8) {
                Text("\(s.conv.inviter ?? s.conv.others.first ?? "Someone") wants to chat with you. They do not know whether you read this until you answer.")
                    .font(.callout).accessibilityIdentifier("requestWords")
                HStack {
                    Button("Accept") { Task { await answer(.accept) } }.buttonStyle(.borderedProminent).tint(Theme.accent)
                        .accessibilityIdentifier("requestAccept")
                    Button("Decline") { Task { await answer(.decline) } }.buttonStyle(.bordered).accessibilityIdentifier("requestDecline")
                    Button("Block", role: .destructive) { confirmBlock = true }.buttonStyle(.bordered).accessibilityIdentifier("requestBlock")
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.cardRaised)
        }
        if let o = s.conv.offer {
            VStack(alignment: .leading, spacing: 8) {
                Text("\(o.inviter) added you to a conversation that replaces the one you have with \(o.previous.joined(separator: ", ")). The offered one is with \(o.offered.joined(separator: ", ")).")
                    .font(.callout).accessibilityIdentifier("offerWords")
                Text("A device removed and added back while it was away looks exactly like someone making a second copy, so nothing changes until you choose. Meanwhile this conversation goes on as it is.")
                    .font(.footnote).foregroundStyle(Theme.secondaryText)
                HStack {
                    Button("Replace it") { Task { do { try await chat.engine.confirmReplace(gid) } catch { self.error = chatWords(error) } } }
                        .buttonStyle(.borderedProminent).tint(Theme.accent).accessibilityIdentifier("offerReplace")
                    Button("Keep mine") { Task { do { try await chat.engine.declineReplace(gid) } catch { self.error = chatWords(error) } } }
                        .buttonStyle(.bordered).accessibilityIdentifier("offerKeep")
                }
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Theme.cardRaised)
        }
        if !s.conv.active {
            HStack {
                Text("You are no longer in this conversation.").font(.callout)
                Spacer()
                Button("Remove it from this phone") { Task { await chat.engine.removeConversation(gid); model.chatPath = [] } }.font(.callout)
            }
            .padding(12).background(Theme.cardRaised)
        }
        ForEach(s.conv.others.filter { s.changed[$0] == true }, id: \.self) { a in
            NavigationLink(value: ChatRoute.verify(a)) {
                Label("\(a)\u{2019}s safety number changed. Check it before you trust new messages.", systemImage: "exclamationmark.shield")
                    .font(.callout).foregroundStyle(.orange)
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Theme.cardRaised)
        }
        if let error { ErrorLine(message: error).padding(.horizontal, 12).padding(.vertical, 4) }
    }

    private func messages(_ s: ThreadSnapshot) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(s.lines.enumerated()), id: \.element.id) { i, line in
                        if ChatRecords.newDay(i == 0 ? nil : s.lines[i - 1].ts, line.ts) {
                            Text(ChatRecords.dayLabel(line.ts)).font(.caption.weight(.semibold)).foregroundStyle(Theme.secondaryText)
                                .frame(maxWidth: .infinity).padding(.vertical, 6)
                        }
                        if line.kind == "system" {
                            Text(line.text ?? "").font(.caption).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center)
                                .frame(maxWidth: .infinity).padding(.vertical, 2)
                                .accessibilityIdentifier("systemLine")
                        } else {
                            Bubble(line: line, group: s.conv.group, showFrom: i == 0 || s.lines[i - 1].from != line.from || s.lines[i - 1].kind == "system")
                                .id(line.id)
                                .contextMenu { menu(line) }
                        }
                    }
                }
                .padding(.horizontal, 10).padding(.vertical, 8)
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: s.lines.last?.id) { _, last in
                if let last { withAnimation { proxy.scrollTo(last, anchor: .bottom) } }
            }
            .accessibilityIdentifier("chatThread")
        }
    }

    @ViewBuilder private func menu(_ line: ThreadLine) -> some View {
        if !line.deleted, let text = line.text {
            Button { replyTo = line; composing = true } label: { Label("Reply", systemImage: "arrowshape.turn.up.left") }
            Menu {
                ForEach(Self.reactions, id: \.self) { e in
                    Button(e) { Task { do { try await chat.engine.react(gid, to: line.id, emoji: e) } catch { self.error = chatWords(error) } } }
                }
            } label: { Label("React", systemImage: "face.smiling") }
            Button {
                // this phone only (no Universal Clipboard), gone after two minutes
                UIPasteboard.general.setItems([[UTType.plainText.identifier: text]], options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
            } label: { Label("Copy", systemImage: "doc.on.doc") }
        }
        if line.state == .failed {
            Button { Task { try? await chat.engine.retry(gid, line.id) } } label: { Label("Send again", systemImage: "arrow.clockwise") }
        }
    }

    private var composer: some View {
        VStack(spacing: 6) {
            if let r = replyTo {
                HStack {
                    Rectangle().fill(Theme.accent).frame(width: 3)
                    VStack(alignment: .leading) {
                        Text("Reply to \(r.mine ? String(localized: "yourself") : (r.from ?? ""))").font(.caption.bold())
                        Text(r.text ?? "").font(.caption).lineLimit(1).foregroundStyle(Theme.secondaryText)
                    }
                    Spacer()
                    Button { replyTo = nil } label: { Image(systemName: "xmark.circle.fill") }.accessibilityLabel("No reply")
                }
                .frame(height: 34)
                .padding(.horizontal, 12)
            }
            HStack(alignment: .bottom, spacing: 8) {
                // no autocorrection and no content type: the keyboard has less to learn from (the system keyboard
                // may still learn words; a secure field would hide the text from the person too)
                TextField("Message", text: $draft, axis: .vertical)
                    .lineLimit(1...6)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.sentences)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 18))
                    .focused($composing)
                    .accessibilityIdentifier("chatComposer")
                Button { Task { await send() } } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 30))
                }
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityLabel("Send")
                .accessibilityIdentifier("chatSend")
            }
            .padding(.horizontal, 10)
        }
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func send() async {
        let text = draft
        let reply = replyTo?.id
        draft = ""; replyTo = nil; error = nil
        do { try await chat.engine.send(gid, text, replyTo: reply) } catch { draft = text; self.error = chatWords(error) }
    }

    private func answer(_ a: ChatEngine.Answer) async {
        do {
            try await chat.engine.answer(gid, a)
            if a != .accept { model.chatPath = [] }
        } catch { self.error = chatWords(error) }
    }
}

struct Bubble: View {
    let line: ThreadLine
    let group: Bool
    let showFrom: Bool

    var body: some View {
        HStack {
            if line.mine { Spacer(minLength: 50) }
            VStack(alignment: line.mine ? .trailing : .leading, spacing: 3) {
                if group && !line.mine && showFrom, let f = line.from { Text(f).font(.caption2.bold()).foregroundStyle(Theme.tint) }
                VStack(alignment: .leading, spacing: 4) {
                    if let q = line.quote {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(q.from.isEmpty ? String(localized: "Reply") : q.from).font(.caption2.bold())
                            Text(q.text).font(.caption).lineLimit(2)
                        }
                        .padding(6)
                        .background(Color.black.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                    }
                    Text(line.deleted ? String(localized: "This message was deleted.") : (line.text ?? ""))
                        .italic(line.deleted)
                        .textSelection(.disabled)
                        .accessibilityIdentifier(line.mine ? "bubbleMine" : "bubbleTheirs")
                    HStack(spacing: 4) {
                        Text(Date(timeIntervalSince1970: line.ts / 1000), format: .dateTime.hour().minute()).font(.caption2)
                        if line.edited { Text("edited").font(.caption2) }
                        if line.mine {
                            switch line.state {
                            case .sending: Image(systemName: "clock").font(.caption2).accessibilityLabel("Sending")
                            case .failed: Image(systemName: "exclamationmark.circle").font(.caption2).foregroundStyle(Theme.danger).accessibilityLabel("Not sent")
                            default: Image(systemName: "checkmark").font(.caption2).accessibilityLabel("Sent").accessibilityIdentifier("sentMark")
                            }
                        }
                    }
                    .foregroundStyle(line.mine ? Color.white.opacity(0.8) : Theme.secondaryText)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .foregroundStyle(line.mine ? Color.white : Color.primary)
                .background(line.mine ? Theme.accent : Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                if !line.reactions.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(line.reactions, id: \.emoji) { r in
                            Text("\(r.emoji)\(r.people.count > 1 ? " \(r.people.count)" : "")").font(.caption)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(r.mine ? Theme.accent.opacity(0.3) : Theme.cardRaised, in: Capsule())
                        }
                    }
                    .accessibilityIdentifier("reactions")
                }
                if line.state == .failed, let e = line.error { Text(e).font(.caption2).foregroundStyle(Theme.danger) }
            }
            if !line.mine { Spacer(minLength: 50) }
        }
    }
}
