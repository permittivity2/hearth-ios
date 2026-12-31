import SwiftUI
import HearthAPI
import HearthAuth
import HearthCache

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var confirmSignOut = false
    @State private var notify = false
    @State private var lockOn = AppLock.defaultEnabled
    @State private var cleared = false
    @State private var pickingFolder = false
    @State private var folderTick = 0
    @State private var phoneSuggestError: String?

    var body: some View {
        MoreAwareStack {
            List {
                Section {
                    LabeledContent("Address", value: model.account?.email ?? model.active?.email ?? "--")
                    LabeledContent("Suite", value: model.baseDomain ?? "--")
                    if let v = model.index.hearthd { LabeledContent("Suite version", value: "hearthd \(v)") }
                    if let suite = model.api?.suite {
                        Link("Account page", destination: suite.accountBase)
                    }
                    Button("Modify Hearth Domains") { model.signInError = nil; model.showModifyDomains = true }
                        .accessibilityIdentifier("settingsModifyDomains")
                } header: { Text("Account") } footer: {
                    if model.accounts.count > 1 {
                        Text("\(model.accounts.count) accounts attached; the menu by the mail list's title switches between them. Appearance, the lock and the notifications switch are for every account.")
                    }
                }
                .hearthRow()
                if let space = model.account?.space, space.mail != nil || space.drive != nil {
                    Section {
                        if let m = space.mail { SpaceBar(title: String(localized: "Mail"), use: m, count: m.messages.map { String(localized: "\($0) messages") }) }
                        if let d = space.drive { SpaceBar(title: String(localized: "Drive"), use: d, count: d.files.map { String(localized: "\($0) files") }) }
                    } header: { Text("Your space") } footer: {
                        Text("The mail is counted every ten minutes, the drive as it is now.")
                    }
                    .hearthRow()
                }
                if model.index.abilities.isEmpty || (model.index.hasDrive && model.index.canUpload) {
                    Section {
                        Button { pickingFolder = true } label: {
                            LabeledContent("Attachment folder", value: model.attachmentFolderName).id(folderTick)
                        }
                        .accessibilityIdentifier("settingsAttachmentFolder")
                        if model.attachmentFolder != nil {
                            Button("Back to \(AppModel.defaultAttachmentFolder)") { model.attachmentFolder = nil; folderTick += 1 }
                                .accessibilityIdentifier("attachmentFolderReset")
                        }
                    } header: { Text("Attachments") } footer: {
                        Text("Save to Drive puts a message's attachments into this folder of your drive (\(AppModel.defaultAttachmentFolder) is made when it is missing). A name taken there gets a number: nothing is replaced.")
                    }
                    .hearthRow()
                }
                Section {
                    Picker("Swipe right", selection: Binding(get: { model.swipeRight }, set: { model.swipeRight = $0 })) {
                        ForEach(SwipeAction.allCases) { Text($0.title).tag($0) }
                    }
                    .accessibilityIdentifier("swipeRightPicker")
                    Picker("Swipe left", selection: Binding(get: { model.swipeLeft }, set: { model.swipeLeft = $0 })) {
                        ForEach(SwipeAction.allCases) { Text($0.title).tag($0) }
                    }
                    .accessibilityIdentifier("swipeLeftPicker")
                } header: { Text("Mail: swipe actions") } footer: {
                    Text("What a swipe on a message in a list does. A short swipe shows the button, a tap on it does it; a long swipe does it at once. Archive and Trash say so with Undo.")
                }
                .hearthRow()
                Section {
                    Picker("Remote content", selection: Binding(get: { model.remotePolicy }, set: { model.remotePolicy = $0 })) {
                        ForEach(RemotePolicy.allCases) { Text($0.title).tag($0) }
                    }
                    .accessibilityIdentifier("remotePolicyPicker")
                    NavigationLink { TrustedSendersView() } label: { Label("Trusted senders", systemImage: "person.crop.circle.badge.checkmark") }
                        .accessibilityIdentifier("trustedSendersLink")
                    Picker("Show messages as", selection: Binding(get: { model.showAs }, set: { model.showAs = $0 })) {
                        ForEach(ShowAs.allCases) { Text($0.title).tag($0) }
                    }
                    .accessibilityIdentifier("showAsPicker")
                } header: { Text("Mail: reading") } footer: {
                    Text("Remote content is a mail's pictures, styles and fonts on the internet: loading them tells the sender you opened it. Until it is allowed a message shows boxes in their place and a bar with Allow; tracking pixels never load. Contacts are asked of the suite.")
                }
                .hearthRow()
                Section {
                    Toggle("Suggest from my phone's contacts", isOn: Binding(get: { model.suggestPhoneContacts }, set: { on in
                        phoneSuggestError = nil
                        guard on else { model.suggestPhoneContacts = false; return }
                        // iOS asks here, and only here
                        Task {
                            if await PhoneContactsLive.requestAccess() { model.suggestPhoneContacts = true }
                            else { phoneSuggestError = String(localized: "The app may not read this phone's contacts (Settings › Privacy › Contacts).") }
                        }
                    }))
                    .accessibilityIdentifier("suggestPhoneContactsToggle")
                    if let phoneSuggestError { ErrorLine(message: phoneSuggestError) }
                } header: { Text("Mail: writing") } footer: {
                    Text("To, Cc and Bcc suggest addresses as you type: from your contacts, the people you wrote to and the contacts you imported from this phone. Switched on, also from this phone's own contacts (iCloud, Google, Exchange: whatever the phone has). They are read on this phone only and never sent to the server.")
                }
                .hearthRow()
                Section {
                    if model.index.abilities.isEmpty || model.index.hasBlocks {
                        NavigationLink { BlockedAddressesView() } label: { Label("Blocked addresses", systemImage: "hand.raised") }
                            .accessibilityIdentifier("settingsBlocked")
                    }
                    if model.index.abilities.isEmpty || model.index.hasIdentityRows {
                        NavigationLink { IdentitiesView() } label: { Label("Identities", systemImage: "person.text.rectangle") }
                            .accessibilityIdentifier("settingsIdentities")
                    }
                    if model.index.abilities.isEmpty || model.index.hasAIConsents {
                        NavigationLink { AIApprovalsView() } label: { Label("AI approvals", systemImage: "sparkles") }
                            .accessibilityIdentifier("settingsAI")
                    }
                } header: { Text("Mail and AI") } footer: {
                    Text("Blocked addresses refuse mail; identities are the From lines you write from; AI approvals say what may be sent to the suite's AI.")
                }
                .hearthRow()
                Section {
                    NavigationLink { TabOrderView() } label: { Label("Tab order", systemImage: "rectangle.3.group") }
                        .accessibilityIdentifier("settingsTabOrder")
                    Picker("Appearance", selection: Binding(get: { model.appearance }, set: { model.appearance = $0 })) {
                        ForEach(Appearance.allCases) { Text($0.label).tag($0) }
                    }
                    .accessibilityIdentifier("appearancePicker")
                } header: { Text("Look") } footer: {
                    Text("System follows the light or dark setting of this device.")
                }
                .hearthRow()
                Section {
                    Picker("Sign-in sheet", selection: Binding(get: { model.signInMode }, set: { model.signInMode = $0 })) {
                        Text("Private").tag(SignInMode.private)
                        Text("Shared with Safari").tag(SignInMode.safari)
                    }
                    .accessibilityIdentifier("signInModePicker")
                } header: { Text("Next sign-in") } footer: {
                    SignInModeFooter(mode: model.signInMode)
                }
                .hearthRow()
                Section {
                    Toggle("Lock with \(model.lock.biometryName)", isOn: $lockOn)
                        // written only when the person flips it (not when the page shows the stored value): a stored
                        // value is their choice (`AppLock`)
                        .onChange(of: lockOn) { _, v in if v != model.lock.enabled { model.lock.enabled = v } }
                        .accessibilityIdentifier("lockToggle")
                    if !model.lock.available {
                        Text("This device has no passcode, so the app cannot lock.").font(.footnote).foregroundStyle(Theme.secondaryText)
                    }
                    Toggle("Notify me of new mail", isOn: $notify)
                        .onChange(of: notify) { _, v in
                            model.notifyNewMail = v
                            if v { Task { _ = await Notifier.requestPermission() } }
                        }
                        .accessibilityIdentifier("notifyToggle")
                } header: { Text("On this device") } footer: {
                    Text("For every attached account. iOS checks for new mail in the background when it sees fit -- not on a schedule; opening the app always checks, and while it is open the other accounts are checked every two minutes.")
                }
                .hearthRow()
                Section {
                    LabeledContent("Lists kept", value: "\(model.cache.listCount)")
                    LabeledContent("Waiting in the outbox", value: "\(model.outboxCount)")
                    Button("Clear the copy on this device") {
                        model.cache.clearLists()
                        cleared = true
                    }
                    .accessibilityIdentifier("clearCacheButton")
                    if cleared { Text("Cleared.").font(.footnote).foregroundStyle(Theme.secondaryText) }
                } header: { Text("Offline copy") }
                .hearthRow()
                Section("About") {
                    LabeledContent("Version", value: "\(AppConfig.version) (\(AppConfig.build))")
                    if let src = AppConfig.sourceURL { Link("Source code (Apache-2.0)", destination: src) }
                }
                .hearthRow()
                Section {
                    Button(model.accounts.count > 1 ? "Sign out of this account" : "Sign out", role: .destructive) { confirmSignOut = true }
                        .accessibilityIdentifier("signOutButton")
                }
                .hearthRow()
            }
            .hearthList()
            .navigationTitle("Settings")
            .titleWithInvites(String(localized: "Settings"), enabled: model.active?.invites != nil)
            .confirmationDialog("Sign out of \(model.active?.label ?? "")? The app is disconnected from it and its copy on this device is removed.", isPresented: $confirmSignOut, titleVisibility: .visible) {
                Button("Sign out", role: .destructive) { Task { await model.signOut() } }
            }
            .sheet(isPresented: $pickingFolder) {
                FolderPicker(title: String(localized: "Attachment folder"), actionLabel: String(localized: "Use this folder"), start: model.attachmentFolder ?? []) { chain in
                    model.attachmentFolder = chain
                    folderTick += 1
                }
            }
            .task { await model.refreshAccount() }
            .onAppear {
                notify = model.notifyNewMail
                lockOn = model.lock.enabled
                model.refreshOutboxCount()
            }
        }
    }
}

/// What each sign-in sheet means, in words (Settings and the onboarding).
struct SignInModeFooter: View {
    let mode: SignInMode
    var body: some View {
        switch mode {
        case .private:
            Text("Private: the suite's sign-in page opens on its own, with no question from iOS first. It shares nothing with Safari, so you type your password (and your second factor, if you have one) each time you sign in. The app then stays signed in.")
        case .safari:
            Text("Shared with Safari: iOS first asks whether the app may use the suite's login address (tap Continue). The page shares Safari's cookies, so if you are signed in there, or Safari is a browser your suite trusts, you skip the password or the second factor.")
        }
    }
}

/// One "Your space" row: the use in words and a bar (none without a limit).
struct SpaceBar: View {
    let title: String
    let use: SpaceUse
    let count: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.body.weight(.semibold))
                Spacer()
                Text(SpaceWords.limitWords(use)).font(.caption).foregroundStyle(Theme.secondaryText)
            }
            if let f = use.fraction {
                ProgressView(value: f).tint(use.isOver || f > 0.9 ? .red : Theme.tint)
            }
            Text([SpaceWords.line(use), count].compactMap { $0 }.joined(separator: " · ")).font(.footnote).foregroundStyle(use.isOver ? .red : Theme.secondaryText)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("space-\(title)")
    }
}
