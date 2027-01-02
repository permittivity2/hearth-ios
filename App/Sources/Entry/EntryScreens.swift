import SwiftUI
import HearthEntry

/// Setting an Entry Code: the kind (an even 2 x 2), the code entered, the code entered again, saved.
struct EntrySetupView: View {
    @Environment(AppModel.self) private var model
    var title: String = String(localized: "Set an Entry Code")
    var onDone: () -> Void = {}
    var onCancel: (() -> Void)?
    @State private var kind: EntryKind?
    @State private var first = EntryInput()
    @State private var second = EntryInput()
    @State private var again = false
    @State private var error: String?
    @State private var failed = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(title).font(.title2.bold()).accessibilityIdentifier("entrySetupTitle")
                if let k = kind {
                    Text(again ? "Enter it once more." : k.pictures ? "Pick 4 to 10 pictures, in an order you will remember." : "Type 4 to 32 characters.")
                        .foregroundStyle(Theme.secondaryText).accessibilityIdentifier("entrySetupStep")
                    EntryEntryField(kind: k, input: again ? $second : $first, id: again ? "entryConfirm" : "entryNew", onSubmit: { Task { next() } })
                        .id(again)
                    if let error { ErrorLine(message: error).accessibilityIdentifier("entrySetupError") }
                    Button { next() } label: { Text(again ? "Save" : "Next").frame(maxWidth: .infinity).padding(.vertical, 4) }
                        .buttonStyle(.borderedProminent).tint(Theme.accent)
                        .disabled((again ? second : first).isEmpty)
                        .accessibilityIdentifier("entrySetupNext")
                    HStack {
                        Button("Another kind") { reset(); kind = nil }.accessibilityIdentifier("entrySetupKind")
                        Spacer()
                        if let onCancel { Button("Cancel", action: onCancel).accessibilityIdentifier("entrySetupCancel") }
                    }
                    .font(.footnote)
                } else {
                    Text("Choose what your code is made of.").foregroundStyle(Theme.secondaryText)
                    EntryKindChooser { kind = $0; reset() }
                    Text("Nothing else opens the app on this phone: not Face ID, not the phone\u{2019}s own lock. If you forget the code, you sign in again and choose a new one; nothing is lost.")
                        .font(.footnote).foregroundStyle(Theme.secondaryText)
                    if let onCancel { Button("Cancel", action: onCancel).font(.footnote).accessibilityIdentifier("entrySetupCancel") }
                }
            }
            .padding(20)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.background)
    }

    private func reset() { first.wipe(); second.wipe(); again = false; error = nil }

    private func next() {
        guard let k = kind else { return }
        if !again {
            if let p = first.problem(k) { error = p; return }
            error = nil; again = true
            return
        }
        if second != first {
            error = String(localized: "Those are not the same. Enter it again.")
            first.wipe(); second.wipe(); again = false
            return
        }
        if model.entry.set(kind: k, text: first.text, picks: first.picks) {
            first.wipe(); second.wipe()
            onDone()
        } else {
            error = String(localized: "The phone could not keep the code. Try again.")
        }
    }
}

/// The first offer, once after signing in (and once after the update for people who had the old Face ID lock).
struct EntryOfferView: View {
    @Environment(AppModel.self) private var model
    @State private var setting = false

    var body: some View {
        if setting {
            EntrySetupView(onDone: { setting = false }, onCancel: { setting = false })
        } else {
            VStack(spacing: 18) {
                Spacer()
                Image(systemName: "lock.shield.fill").font(.system(size: 52)).foregroundStyle(Theme.tint)
                Text("An Entry Code for this phone?").font(.title2.bold()).multilineTextAlignment(.center)
                    .accessibilityIdentifier("entryOfferTitle")
                Text("A short code, or a few pictures, asked before the app opens. It is optional and only for this phone. It is a gate, not encryption: your mail and chats keep their own protection. Nothing else opens the app, not even Face ID.")
                    .foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center)
                if model.entry.hadOldLock {
                    Text("The Face ID lock of earlier versions is gone: an Entry Code replaces it.")
                        .font(.callout).multilineTextAlignment(.center).accessibilityIdentifier("entryOfferOldLock")
                }
                Button { setting = true } label: { Text("Set an Entry Code").frame(maxWidth: 280) }
                    .buttonStyle(.borderedProminent).tint(Theme.accent)
                    .accessibilityIdentifier("entryOfferSet")
                Button("Not now") { model.entry.answerOfferNotNow() }.accessibilityIdentifier("entryOfferNotNow")
                Text("You can set one later in Settings.").font(.footnote).foregroundStyle(Theme.secondaryText)
                Spacer()
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.background)
        }
    }
}

/// The screen that stands in front of the whole app while the code is asked. Nothing behind it is reachable.
struct EntryGateView: View {
    @Environment(AppModel.self) private var model
    @State private var input = EntryInput()
    @State private var message: String?
    @State private var confirmForgot = false

    private var gate: EntryGate { model.entry }
    /// The realm's name when the suite sends one, else the app's own.
    private var title: String {
        let n = model.active?.account?.realmName?.trimmingCharacters(in: .whitespaces) ?? ""
        return n.isEmpty ? AppConfig.appName : n
    }

    var body: some View {
        Group {
            if gate.choosingNew {
                EntrySetupView(title: String(localized: "Choose a new Entry Code"), onDone: {})
            } else if let kind = gate.kind {
                ScrollView {
                    VStack(spacing: 16) {
                        Image(systemName: "lock.fill").font(.system(size: 44)).foregroundStyle(Theme.tint).padding(.top, 24)
                        Text(title).font(.title2.bold()).accessibilityIdentifier("entryGateTitle")
                        Text(kind.pictures ? "Pick your pictures, in order." : "Type your Entry Code.")
                            .foregroundStyle(Theme.secondaryText).accessibilityIdentifier("entryGateAsk")
                        EntryEntryField(kind: kind, input: $input, id: "entryGate", onSubmit: { open(kind) })
                        if let message { ErrorLine(message: message).accessibilityIdentifier("entryGateError") }
                        EntryCountdown(gate: gate)
                        Button { open(kind) } label: { Text("Open").frame(maxWidth: 260).padding(.vertical, 4) }
                            .buttonStyle(.borderedProminent).tint(Theme.accent)
                            .disabled(input.isEmpty)
                            .accessibilityIdentifier("entryOpen")
                        Button("Forgot it?") { confirmForgot = true }.font(.footnote).accessibilityIdentifier("entryForgot")
                        if gate.forgotBusy { ProgressView() }
                        if let e = gate.forgotError { ErrorLine(message: e).accessibilityIdentifier("entryForgotError") }
                    }
                    .padding(20)
                    .frame(maxWidth: 560)
                    .frame(maxWidth: .infinity)
                }
            } else {
                Color.clear
            }
        }
        .background(Theme.background.ignoresSafeArea())
        .confirmationDialog("Forgot the Entry Code?", isPresented: $confirmForgot, titleVisibility: .visible) {
            Button("Sign in again") { Task { await model.forgotEntryCode() } }
        } message: {
            Text("You sign in again with your password and second factor, then choose a new Entry Code. Nothing is lost.")
        }
    }

    private func open(_ kind: EntryKind) {
        guard !input.isEmpty else { return }
        switch gate.check(kind: kind, text: input.text, picks: input.picks) {
        case .opened: message = nil
        case .wrong(let left, let wait):
            message = String(localized: "That is not your Entry Code.") + (wait == 0 && left > 0 ? "" : "")
        case .waiting: message = nil
        case .noCode: break
        }
        input.wipe()
    }
}

/// Asks for the current code before a change in Settings (turning it off, changing it, nothing else).
struct EntryAskView: View {
    @Environment(AppModel.self) private var model
    let title: String
    let onRight: () -> Void
    let onCancel: () -> Void
    @State private var input = EntryInput()
    @State private var message: String?

    var body: some View {
        if let kind = model.entry.kind {
            ScrollView {
                VStack(spacing: 16) {
                    Text(title).font(.title3.bold()).accessibilityIdentifier("entryAskTitle")
                    EntryEntryField(kind: kind, input: $input, id: "entryAsk", onSubmit: { try_(kind) })
                    if let message { ErrorLine(message: message).accessibilityIdentifier("entryAskError") }
                    EntryCountdown(gate: model.entry)
                    Button { try_(kind) } label: { Text("Continue").frame(maxWidth: 260).padding(.vertical, 4) }
                        .buttonStyle(.borderedProminent).tint(Theme.accent)
                        .disabled(input.isEmpty)
                        .accessibilityIdentifier("entryAskGo")
                    Button("Cancel", action: onCancel).font(.footnote).accessibilityIdentifier("entryAskCancel")
                }
                .padding(20)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
            }
            .background(Theme.background)
        }
    }

    private func try_(_ kind: EntryKind) {
        guard !input.isEmpty else { return }
        let r = model.entry.verify(kind: kind, text: input.text, picks: input.picks)
        input.wipe()
        switch r {
        case .opened: message = nil; onRight()
        case .wrong: message = String(localized: "That is not your Entry Code.")
        case .waiting, .noCode: message = nil
        }
    }
}

/// Settings > Entry Code.
struct EntrySettingsView: View {
    @Environment(AppModel.self) private var model
    enum Flow: Identifiable { case set, askOff, askChange, change; var id: Int { hashValue } }
    @State private var flow: Flow?
    @State private var timeoutText = ""
    @State private var timeoutMessage: String?

    private var gate: EntryGate { model.entry }

    var body: some View {
        List {
            Section {
                Toggle("Entry Code", isOn: Binding(get: { gate.hasCode }, set: { on in flow = on ? .set : .askOff }))
                    .accessibilityIdentifier("entryToggle")
                if gate.hasCode, let k = gate.kind {
                    LabeledContent("Made of", value: k.label)
                    Button("Change the Entry Code") { flow = .askChange }.accessibilityIdentifier("entryChange")
                }
            } footer: {
                Text("An optional code, or pictures, asked before the app opens on this phone. Nothing else opens the app: not Face ID, not the phone\u{2019}s own lock. It is a gate, not encryption.")
            }
            if gate.hasCode {
                Section {
                    LabeledContent("Asked again after", value: EntryTimeout.say(gate.timeoutMinutes))
                        .accessibilityIdentifier("entryTimeoutValue")
                    TextField("For example 90, 2h30m or 1d", text: $timeoutText)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("entryTimeoutField")
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            ForEach(EntryTimeout.presets.filter { $0.minutes <= gate.maxMinutes }, id: \.minutes) { p in
                                Button(p.label) { timeoutText = String(p.minutes) }.buttonStyle(.bordered)
                                    .accessibilityIdentifier("entryPreset-\(p.minutes)")
                            }
                        }
                    }
                    Button("Save") { saveTimeout() }.accessibilityIdentifier("entryTimeoutSave")
                    if let m = timeoutMessage { Text(m).font(.footnote).accessibilityIdentifier("entryTimeoutMessage") }
                } header: { Text("Asking again") } footer: {
                    Text("The app asks again after it was away this long, after the phone restarts or the app was closed, and after the hidden lock: press and hold the top of the screen, in the middle of the bar, to lock the app at once. The most is \(EntryTimeout.say(gate.maxMinutes)).")
                }
                Section {
                    Text("Three wrong tries wait 10 minutes; more wrong tries wait longer. \u{201C}Forgot it?\u{201D} on the code screen signs you in again (password and second factor) and lets you choose a new one; nothing is lost.")
                        .font(.footnote).foregroundStyle(Theme.secondaryText)
                }
            }
        }
        .hearthList()
        .navigationTitle("Entry Code")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $flow) { f in
            switch f {
            case .set, .change:
                EntrySetupView(title: f == .set ? String(localized: "Set an Entry Code") : String(localized: "Change the Entry Code"),
                               onDone: { flow = nil }, onCancel: { flow = nil })
                    .interactiveDismissDisabled()
            case .askOff:
                EntryAskView(title: String(localized: "Type your Entry Code to turn it off."), onRight: { gate.turnOff(); flow = nil }, onCancel: { flow = nil })
                    .interactiveDismissDisabled()
            case .askChange:
                EntryAskView(title: String(localized: "Type your Entry Code to change it."), onRight: { flow = .change }, onCancel: { flow = nil })
                    .interactiveDismissDisabled()
            }
        }
        .onAppear { timeoutText = "" }
    }

    private func saveTimeout() {
        switch EntryTimeout.parse(timeoutText, maxMinutes: gate.maxMinutes) {
        case .ok(let m):
            gate.setTimeout(minutes: m)
            timeoutMessage = String(localized: "The app asks again after \(EntryTimeout.say(m)).")
            timeoutText = ""
        case .bad(let why):
            timeoutMessage = why
        }
    }
}

/// While a code is set and the app is not in front (the app switcher's picture) the whole app is hidden: no mail, no chat.
struct EntryShield: View {
    var body: some View {
        ZStack {
            Theme.background
            VStack(spacing: 10) {
                Image(systemName: "lock.fill").font(.system(size: 40)).foregroundStyle(Theme.tint)
                Text(AppConfig.appName).font(.title3.bold())
            }
        }
        .ignoresSafeArea()
        .accessibilityIdentifier("entryShield")
    }
}
