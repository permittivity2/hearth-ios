import SwiftUI
import CoreImage
import CoreImage.CIFilterBuiltins
import UserNotifications
import HearthChat
import HearthChatKit

/// A conversation's people and name: rename (groups), add someone by address, take someone out, leave.
struct ChatInfoView: View {
    @Environment(AppModel.self) private var model
    let chat: ChatModel
    let gid: String
    @State private var snap: ThreadSnapshot?
    @State private var name = ""
    @State private var add = ""
    @State private var busy = false
    @State private var error: String?
    @State private var confirmLeave = false
    @State private var removing: String?

    var body: some View {
        List {
            if let s = snap {
                Section {
                    TextField("Name", text: $name).autocorrectionDisabled().accessibilityIdentifier("chatRenameField")
                    Button("Save the name") { run { try await chat.engine.rename(gid, name) } }
                        .disabled(busy || name == (s.conv.named ? s.conv.title : "") || !s.conv.active)
                        .accessibilityIdentifier("chatRename")
                } header: { Text("Name") } footer: {
                    Text("Everyone in the conversation sees it. It is encrypted like the messages: the realm never sees it.")
                }
                Section("People (\(s.conv.people.count) of at most \(ChatRecords.maxPeople))") {
                    ForEach(s.conv.people, id: \.self) { a in
                        HStack {
                            Text(a == chat.address ? "\(a) (you)" : a).lineLimit(1)
                            if s.verified[a] == true { Image(systemName: "checkmark.seal.fill").foregroundStyle(.green).accessibilityLabel("Verified") }
                            Spacer()
                            if a != chat.address {
                                NavigationLink(value: ChatRoute.verify(a)) { Text("Safety number").font(.caption) }
                                    .fixedSize()
                                    .accessibilityIdentifier("verify-\(a)")
                            }
                        }
                        .swipeActions {
                            if a != chat.address && s.conv.group && s.conv.active {
                                Button("Take out", role: .destructive) { removing = a }
                            }
                        }
                        .hearthRow()
                    }
                }
                if s.conv.active && !s.conv.staleAccounts.isEmpty {
                    Section {
                        Text("\(s.conv.staleAccounts.joined(separator: ", ")) set chat up again; their old devices are still in this conversation (they get nothing from your app).")
                        Text(s.conv.staleAccounts.map { "\($0): device list version \(s.conv.staleVersions[$0] ?? 0) here" }.joined(separator: "\n") + "\nRemove old devices fetches their lists again first.")
                            .font(.footnote).foregroundStyle(Theme.secondaryText).accessibilityIdentifier("staleVersions")
                        Button("Remove old devices") { run { try await chat.engine.removeStale(gid) } }
                            .disabled(busy)
                            .accessibilityIdentifier("chatRemoveStale")
                    }
                }
                if s.conv.active {
                    Section {
                        TextField("name@\(chat.baseDomain)", text: $add)
                            .keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
                            .accessibilityIdentifier("chatAddField")
                        Button("Add") {
                            let (list, problem) = ChatRecords.clean(add, me: chat.address)
                            if let problem { error = problem; return }
                            run { try await chat.engine.add(gid, list); add = "" }
                        }
                        .disabled(busy || add.isEmpty)
                        .accessibilityIdentifier("chatAdd")
                    } header: { Text("Add someone") } footer: {
                        Text("Their exact address. They see the conversation from now on, not what was said before.")
                    }
                    Section {
                        Button("Leave this conversation", role: .destructive) { confirmLeave = true }.accessibilityIdentifier("chatLeave")
                    }
                } else {
                    Section {
                        Button("Remove it from this phone", role: .destructive) {
                            Task { await chat.engine.removeConversation(gid); model.chatPath = [] }
                        }
                    }
                }
                if let error { Section { ErrorLine(message: error) } }
            } else {
                ProgressView()
            }
        }
        .hearthList()
        .navigationTitle("About")
        .navigationBarTitleDisplayMode(.inline)
        .task { await chat.engine.refreshTrust(gid) }
        .task(id: chat.tick) {
            snap = await chat.engine.thread(gid, limit: 1)
            if let s = snap, name.isEmpty { name = s.conv.named ? s.conv.title : "" }
        }
        .confirmationDialog("Leave this conversation?", isPresented: $confirmLeave, titleVisibility: .visible) {
            Button("Leave", role: .destructive) { run { try await chat.engine.leave(gid) } }
        } message: { Text("You stop getting its messages.") }
        .confirmationDialog("Take \(removing ?? "") out of this conversation?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
            Button("Take out", role: .destructive) { if let a = removing { run { try await chat.engine.remove(gid, a) } } }
        }
    }

    private func run(_ f: @escaping () async throws -> Void) {
        Task {
            busy = true; error = nil
            defer { busy = false }
            do { try await f() } catch { self.error = chatWords(error) }
        }
    }
}

/// The safety number with a person: 60 digits in twelve groups and a QR code of them; the same on both screens means
/// nobody is in between. One check covers all of their devices.
struct ChatVerifyView: View {
    let chat: ChatModel
    let address: String
    @State private var facts: SafetyFacts?
    @State private var error: String?

    var body: some View {
        List {
            if let f = facts {
                if f.changed {
                    Section {
                        Text("\(f.address)\u{2019}s safety number changed: they set chat up again (a new phone, a reinstall), or someone is in between. Ask them before you trust it.")
                        Button("Accept the new safety number") { Task { await act { try await chat.engine.acceptIdentityChange(f.address) } } }
                            .accessibilityIdentifier("acceptNewSafety")
                    }
                }
                Section {
                    Text("Compare these 60 digits with **\(f.address)**, in person or on a call you trust. If they are the same on both screens, nobody is in between: mark them verified. One check covers all of their devices.")
                        .font(.callout)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 8) {
                        ForEach(Array(f.groups.enumerated()), id: \.offset) { _, g in
                            Text(g).font(.system(.body, design: .monospaced))
                        }
                    }
                    .padding(.vertical, 6)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Safety number: \(f.groups.joined(separator: ", "))")
                    .accessibilityIdentifier("safetyNumber")
                    .accessibilityValue(f.groups.joined())
                    if let img = QRCode.image(f.qr) {
                        Image(uiImage: img).interpolation(.none).resizable().scaledToFit().frame(maxWidth: 220)
                            .frame(maxWidth: .infinity)
                            .accessibilityLabel("QR code of the safety number")
                            .accessibilityIdentifier("safetyQR")
                    }
                    Text("The same number as a QR code (scanning it comes later).").font(.footnote).foregroundStyle(Theme.secondaryText)
                }
                Section {
                    if f.verified {
                        Label("Verified", systemImage: "checkmark.seal.fill").foregroundStyle(.green).accessibilityIdentifier("verifiedMark")
                        Button("Remove the verified mark") { Task { await act { try await chat.engine.setVerified(f.address, false) } } }
                    } else {
                        Button("They match: mark as verified") { Task { await act { try await chat.engine.setVerified(f.address, true) } } }
                            .disabled(f.changed)
                            .accessibilityIdentifier("markVerified")
                    }
                }
                if !f.devices.isEmpty {
                    Section("Their chat devices") { ForEach(f.devices, id: \.self) { Text($0) } }
                }
            } else if let error {
                ErrorLine(message: error)
            } else {
                ProgressView()
            }
        }
        .hearthList()
        .navigationTitle("Safety number")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: chat.tick) { await load() }
    }

    private func load() async {
        do { facts = try await chat.engine.safety(address) } catch { self.error = chatWords(error) }
    }

    private func act(_ f: () async throws -> Void) async {
        do { try await f(); await load() } catch { self.error = chatWords(error) }
    }
}

enum QRCode {
    /// A QR code drawn on the phone (CoreImage), never fetched.
    static func image(_ text: String) -> UIImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = "M"
        guard let out = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let cg = CIContext().createCGImage(out, from: out.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// Chat's settings: who may start a chat with me, message requests (the realm's `chat-settings`); the lock (when it
/// asks, the wipe, the passcode); notifications (content-free); this account's chat devices; forget chat here.
struct ChatSettingsView: View {
    @Environment(AppModel.self) private var model
    let chat: ChatModel
    @State private var settings: ChatSettings?
    @State private var window: UnlockWindowChoice = .everyOpen
    @State private var wipe = 0
    @State private var devices: [ChatDeviceRow] = []
    @State private var error: String?
    @State private var saved: String?
    @State private var showChange = false
    @State private var confirmForget = false
    @State private var notify = UserDefaults.standard.bool(forKey: ChatModel.notifyKey)
    @State private var loaded = false

    var body: some View {
        List {
            Section {
                if let s = settings {
                    Picker("Who can start a chat with me", selection: Binding(get: { s.whoMayStart }, set: { v in save(who: v) })) {
                        Text("Anyone on \(chat.baseDomain)").tag(ChatSettings.Who.anyone)
                        Text("Only people I have chatted with").tag(ChatSettings.Who.known)
                    }
                    .accessibilityIdentifier("chatWhoMayStart")
                    Toggle("Message requests", isOn: Binding(get: { s.messageRequests }, set: { v in save(requests: v) }))
                        .accessibilityIdentifier("chatMessageRequests")
                } else { ProgressView() }
            } header: { Text("Who can start a chat with me") } footer: {
                Text("Nobody can search for you: only someone who types your exact address can find you at all. With message requests on, a first message from someone new waits in Requests until you answer.")
            }
            Section {
                Picker("Ask for the passcode", selection: $window) {
                    ForEach(UnlockWindowChoice.allCases) { Text($0.label).tag($0) }
                }
                .accessibilityIdentifier("chatLockWindow")
                WipePicker(wipe: $wipe)
                Button("Save the lock setting") { Task { await saveLock() } }
                    .disabled(window == chat.lockFacts.window && wipe == chat.lockFacts.wipeAfter)
                    .accessibilityIdentifier("chatSaveLock")
                Button("Change the passcode") { showChange = true }.accessibilityIdentifier("chatChangePasscode")
            } header: { Text("The lock") } footer: {
                Text("Your passcode is \(kindWords); chat asks for it \(chat.lockFacts.window.words), and always after the phone restarts. \(chat.lockFacts.wipeAfter > 0 ? String(localized: "After \(chat.lockFacts.wipeAfter) wrong passcodes in a row, chat on this phone is erased.") : String(localized: "Wrong passcodes are never erased: each wrong guess past four waits longer.")) Chat has its own lock, apart from the app's Face ID lock.")
            }
            Section {
                Toggle("Notify me of new messages", isOn: Binding(get: { notify }, set: { v in Task { await setNotify(v) } }))
                    .accessibilityIdentifier("chatNotify")
            } header: { Text("Notifications") } footer: {
                Text("About every 15 minutes while the app is in the background, it asks whether something waits, without opening your messages. The notification says only \u{201C}New message\u{201D}: never who wrote or what.")
            }
            Section {
                ForEach(devices) { d in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(d.label.isEmpty ? d.kind : d.label) + Text(d.current ? String(localized: " (this phone)") : "")
                            Text(d.kind).font(.caption).foregroundStyle(Theme.secondaryText)
                        }
                        Spacer()
                    }
                    .swipeActions {
                        if !d.current {
                            Button("Remove", role: .destructive) { Task { do { try await chat.engine.removeDevice(d.id); await loadDevices() } catch { self.error = chatWords(error) } } }
                        }
                    }
                    .hearthRow()
                }
            } header: { Text("Your chat devices") } footer: {
                Text("Each browser and app you chat from is a device of its own, with its own copy of what it received. History does not move between them.")
            }
            Section {
                LabeledContent("Encrypted on this phone", value: EnclaveSecret.enclave ? String(localized: "with the Secure Enclave") : String(localized: "with the Keychain (no Secure Enclave here)"))
                LabeledContent("Chat core", value: coreVersion())
                Button("Forget chat on this phone", role: .destructive) { confirmForget = true }.accessibilityIdentifier("chatForget")
            } footer: {
                Text("Forgetting deletes every message on this phone and removes it from your chat devices.")
            }
        }
        .hearthList()
        .safeAreaInset(edge: .top) {
            if saved != nil || error != nil {
                VStack(alignment: .leading, spacing: 4) {
                    if let saved { Text(saved).font(.callout).accessibilityIdentifier("chatSaved") }
                    if let error { ErrorLine(message: error) }
                }
                .padding(10).frame(maxWidth: .infinity, alignment: .leading).background(.bar)
            }
        }
        .navigationTitle("Chat settings")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard !loaded else { return }
            loaded = true
            window = chat.lockFacts.window
            wipe = chat.lockFacts.wipeAfter
            do { settings = try await chat.engine.settings() } catch { self.error = chatWords(error) }
            await loadDevices()
        }
        .sheet(isPresented: $showChange) { ChangePasscodeView(chat: chat) { saved = String(localized: "The new passcode is in place.") }.chatShield() }
        .confirmationDialog("Forget chat on this phone?", isPresented: $confirmForget, titleVisibility: .visible) {
            Button("Forget", role: .destructive) { Task { await chat.forget(); model.chatPath = [] } }
        } message: {
            Text("Every message stored here is deleted, and this phone is removed from your chat devices -- at once, or as soon as the realm can be reached. This cannot be undone.")
        }
    }

    private var kindWords: String {
        switch chat.lockFacts.kind { case .pin: String(localized: "a PIN"); case .passphrase: String(localized: "a passphrase"); case .animals: String(localized: "animals from the grid") }
    }

    private func save(who: ChatSettings.Who? = nil, requests: Bool? = nil) {
        Task {
            do { settings = try await chat.engine.setSettings(who: who, requests: requests); saved = String(localized: "Saved.") } catch { self.error = chatWords(error) }
        }
    }

    private func saveLock() async {
        do {
            try await chat.engine.setLock(window: window.core, wipeAfter: UInt32(wipe))
            await chat.readLockFacts()
            saved = String(localized: "The new lock setting is in place.")
        } catch { self.error = chatWords(error) }
    }

    private func loadDevices() async {
        devices = (try? await chat.engine.devices()) ?? devices
    }

    /// The permission is asked here, when the person turns notifications on -- never at launch.
    private func setNotify(_ on: Bool) async {
        if on {
            let ok = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
            if !ok { error = String(localized: "iOS did not allow notifications for the app: Settings > Notifications."); notify = false; return }
        }
        notify = on
        chat.notify = on
    }
}

/// A new passcode in three steps: the current one, the new one, the new one again. The messages stay as they are;
/// only the passcode that opens them changes.
struct ChangePasscodeView: View {
    @Environment(\.dismiss) private var dismiss
    let chat: ChatModel
    let done: () -> Void
    @State private var old = PasscodeEntry(kind: .pin, limits: .core)
    @State private var setup = PasscodeSetup(kind: .pin, limits: .core)
    @State private var step = 0
    @State private var busy = false
    @State private var error: String?
    private let limits = PasscodeLimits.core

    var body: some View {
        NavigationStack {
            Form {
                if step == 0 {
                    Section("Your current passcode") {
                        PasscodeInput(entry: $old, limits: limits, id: "old")
                    }
                } else {
                    Section {
                        PasscodeKindPicker(kind: Binding(get: { setup.kind }, set: { setup.choose($0) }))
                        if setup.step == .enter {
                            PasscodeInput(entry: Binding(get: { setup.first }, set: { v in setup.edit { $0 = v } }), limits: limits, id: "new",
                                          legend: String(localized: "Pick \(limits.minAnimals) to \(limits.maxAnimals) animals, in an order you will remember."))
                            StrengthLine(entry: setup.first, limits: limits)
                        } else {
                            Text("Enter it again.").font(.callout)
                            PasscodeInput(entry: $setup.second, limits: limits, id: "new2")
                        }
                    } header: { Text("The new passcode") } footer: {
                        Text("Your messages stay as they are; only the passcode that opens them changes. Forgetting the new one loses the messages on this phone.")
                    }
                }
                if let e = error ?? setup.error { Section { ErrorLine(message: e) } }
                Section {
                    Button(busy ? "Changing\u{2026}" : step == 0 ? "Next" : setup.step == .enter ? "Next" : "Change the passcode") { Task { await next() } }
                        .disabled(busy)
                        .accessibilityIdentifier("changeNext")
                }
            }
            .navigationTitle("Change the passcode")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { old.wipe(); setup.wipe(); dismiss() } } }
            .onAppear { old = PasscodeEntry(kind: chat.lockFacts.kind, limits: limits) }
        }
    }

    private func next() async {
        error = nil
        if step == 0 {
            if old.isEmpty { error = String(localized: "Your current passcode first."); return }
            step = 1; return
        }
        if setup.step == .enter { setup.next(); return }
        setup.next()
        guard setup.step == .ready else { return }
        busy = true
        defer { busy = false }
        do {
            try await chat.engine.changePasscode(old: old.core, new: setup.first.core)
            old.wipe(); setup.wipe()
            await chat.readLockFacts()
            done()
            dismiss()
        } catch {
            setup.back(); step = 0; old.wipe()
            if case ChatError.WrongPasscode = error { self.error = String(localized: "That is not your current passcode.") }
            else if case ChatError.Wiped = error { await chat.forget(); dismiss() }
            else { self.error = chatWords(error) }
        }
    }
}
