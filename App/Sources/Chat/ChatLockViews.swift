import SwiftUI
import HearthChat
import HearthChatKit

/// The passcode's field for its kind: a PIN or a passphrase in a secure field (never in the keyboard's learning: a
/// secure field is not learned from), or the animal grid.
struct PasscodeInput: View {
    @Binding var entry: PasscodeEntry
    let limits: PasscodeLimits
    var id: String = "passcode"
    var legend: String?
    var onSubmit: () -> Void = {}
    @FocusState private var typing: Bool

    var body: some View {
        switch entry.kind {
        case .pin:
            SecureField("PIN (\(limits.minPin) digits or more)", text: $entry.text)
                .keyboardType(.numberPad)
                .focused($typing)
                // the number pad has no return key: Done puts it away
                .toolbar {
                    if typing {
                        ToolbarItemGroup(placement: .keyboard) {
                            Spacer()
                            Button("Done") { typing = false }.accessibilityIdentifier("keyboardDone")
                        }
                    }
                }
                .onSubmit(onSubmit)
                .accessibilityIdentifier("\(id)-pin")
        case .passphrase:
            SecureField("Passphrase (\(limits.minPassphrase) characters or more)", text: $entry.text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .onSubmit(onSubmit)
                .accessibilityIdentifier("\(id)-passphrase")
        case .animals:
            AnimalGrid(picks: Binding(get: { entry.animals }, set: { entry.animals = $0 }), limits: limits, id: id, legend: legend)
        }
    }
}

/// The animal grid: the 24 animals shuffled every time it is shown (and again when the app comes back to the
/// foreground), picked in order, each once; a picked tile is marked (and cannot be picked twice), the order is never
/// shown, only how many.
/// The whole chat screen is covered while the app is inactive, in the app switcher, or while the screen is recorded
/// (`ChatShield`).
struct AnimalGrid: View {
    @Binding var picks: AnimalPicks
    let limits: PasscodeLimits
    var id: String = "passcode"
    var legend: String?
    @State private var order = Animals.shuffled()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let legend { Text(legend).font(.callout).foregroundStyle(Theme.secondaryText) }
            // a plain Grid, not a lazy one: every tile exists at once (VoiceOver and the UI tests reach each animal)
            Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                ForEach(0..<(order.count + 3) / 4, id: \.self) { row in
                    GridRow {
                        ForEach(order[(row * 4)..<min(order.count, row * 4 + 4)], id: \.self) { i in tile(i) }
                    }
                }
            }
            HStack {
                Text("\(picks.picks.count) picked (\(limits.minAnimals) to \(limits.maxAnimals))")
                    .font(.footnote).foregroundStyle(Theme.secondaryText)
                    .accessibilityIdentifier("\(id)-animal-count")
                Spacer()
                Button("Remove last") { picks.removeLast() }.disabled(picks.picks.isEmpty).accessibilityIdentifier("\(id)-animal-undo")
                Button("Clear") { picks.clear() }.disabled(picks.picks.isEmpty).accessibilityIdentifier("\(id)-animal-clear")
            }
            .font(.footnote)
        }
        .onAppear { order = Animals.shuffled() }
        .onChange(of: scenePhase) { _, p in if p == .active { order = Animals.shuffled() } }
    }

    private func tile(_ i: Int) -> some View {
        let name = Animals.names[i]
        let picked = picks.picks.contains(i)
        return Button {
            if picks.pick(i) { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
        } label: {
            VStack(spacing: 4) {
                AnimalIcon(name: name, size: 56)
                    .overlay(alignment: .topTrailing) {
                        if picked { Image(systemName: "checkmark.circle.fill").foregroundStyle(.white, Theme.accent).font(.title3).offset(x: 6, y: -6) }
                    }
                    .opacity(picked ? 0.45 : 1)
                Text(Animals.label(name)).font(.caption2.weight(.medium)).lineLimit(1).minimumScaleFactor(0.7)
                    .foregroundStyle(.primary)
            }
            .padding(4)
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
        .disabled(picked)
        .accessibilityLabel(Animals.label(name))
        .accessibilityValue(picked ? String(localized: "picked") : "")
        .accessibilityIdentifier("\(id)-animal-\(name)")
    }
}

/// The kind of passcode, as three buttons.
struct PasscodeKindPicker: View {
    @Binding var kind: PasscodeKindChoice
    var id = "passcodeKind"
    var body: some View {
        Picker("Kind of passcode", selection: $kind) {
            ForEach(PasscodeKindChoice.allCases) { Text($0.label).tag($0) }
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier(id)
    }
}

/// "Strength: good (about 31 bits)." from the core's estimate.
struct StrengthLine: View {
    let entry: PasscodeEntry
    let limits: PasscodeLimits
    var body: some View {
        if !entry.isEmpty {
            let bits = passcodeStrength(passcode: entry.core)
            let problem = entry.problem(limits)
            Text(PasscodeStrength.line(bits: bits) + " " + (problem ?? String(localized: "Long enough.")))
                .font(.footnote)
                .foregroundStyle(problem == nil ? Theme.secondaryText : Theme.danger)
                .accessibilityIdentifier("strengthLine")
        }
    }
}

/// First use on this phone: the plain words, a name for the device, the passcode (entered twice), when chat asks
/// for it again, the wipe; then the device is registered and its identity published.
struct ChatSetupView: View {
    let chat: ChatModel
    let check: IdentityCheck
    private var existingIdentity: Bool { check == .exists }
    @State private var setup = PasscodeSetup(kind: .pin, limits: .core)
    @State private var window: UnlockWindowChoice = .everyOpen
    @State private var wipe = 0
    @State private var label = ChatDeviceLabel.suggested(isPad: UIDevice.current.userInterfaceIdiom == .pad)
    @State private var ack = false
    @State private var ackOther = false
    @State private var busy = false
    @State private var error: String?
    private let limits = PasscodeLimits.core

    var body: some View {
        ScrollViewReader { proxy in
        Form {
            if case .unknown(let why) = check {
                Section {
                    ErrorLine(message: IdentityCheck.unknownWords)
                        .accessibilityIdentifier("chatSetupUnknown")
                    Text("The realm answered: \(why)").font(.footnote).foregroundStyle(Theme.secondaryText)
                        .accessibilityIdentifier("chatSetupUnknownWhy")
                    Text("Setting chat up here would replace a chat identity your account may have elsewhere, so it waits until the realm answers.")
                        .font(.footnote).foregroundStyle(Theme.secondaryText)
                    Button("Check again") { Task { await chat.checkIdentityAgain() } }
                        .accessibilityIdentifier("chatSetupCheckAgain")
                }
            }
            if chat.pendingRemovals > 0 {
                Section {
                    Text("A chat device of this phone from before is still listed on your account; it is removed as soon as the realm answers.")
                        .font(.footnote).accessibilityIdentifier("chatPendingRemoval")
                }
            }
            Section {
                Text("Chat is end-to-end encrypted: only the people in a conversation can read it. Nobody who runs \(chat.baseDomain), its administrators included, can.")
                Text("This phone keeps your messages encrypted with a passcode you choose now, mixed with a key this phone holds and will not give out\(EnclaveSecret.enclave ? String(localized: " (its Secure Enclave)") : ""). Each phone or browser you use is a device of its own.")
            } header: { Text("Set up chat on this phone") }
            .accessibilityIdentifier("chatSetupIntro")
            Section("Name of this phone") {
                TextField("Name", text: $label)
                    .accessibilityIdentifier("chatSetupLabel")
                Text("The people you chat with see it as one of your devices.").font(.footnote).foregroundStyle(Theme.secondaryText)
            }
            Section {
                PasscodeKindPicker(kind: Binding(get: { setup.kind }, set: { setup.choose($0) }))
                if setup.step == .enter {
                    PasscodeInput(entry: Binding(get: { setup.first }, set: { v in setup.edit { $0 = v } }), limits: limits, id: "setup",
                                  legend: String(localized: "Pick \(limits.minAnimals) to \(limits.maxAnimals) animals, in an order you will remember."))
                    StrengthLine(entry: setup.first, limits: limits)
                } else {
                    Text(setup.kind == .animals ? "Now pick the same animals again, in the same order (the grid is shuffled)." : "Enter it again.")
                        .font(.callout).accessibilityIdentifier("chatSetupConfirmWords")
                    PasscodeInput(entry: $setup.second, limits: limits, id: "confirm")
                    Button("Start again") { setup.back() }.font(.footnote)
                }
                if let e = setup.error { ErrorLine(message: e) }
            } header: { Text("Your Hearth passcode") }
            .id("passcode")
            Section {
                Picker("Ask for the passcode", selection: $window) {
                    ForEach(UnlockWindowChoice.allCases) { Text($0.label).tag($0) }
                }
                .accessibilityIdentifier("chatSetupWindow")
                Text("Always after the phone restarts, whatever you choose here.").font(.footnote).foregroundStyle(Theme.secondaryText)
                WipePicker(wipe: $wipe)
            }
            Section {
                Text("**If you forget this passcode, the messages on this phone are gone.** Hearth cannot recover them: the realm never has your passcode or your messages. A password reset does not bring them back.")
                Toggle("I understand that a forgotten passcode cannot be recovered", isOn: $ack).accessibilityIdentifier("chatSetupAck")
            }
            // said last, beside the button: what setting up here does to the account's other chat device
            if existingIdentity {
                Section {
                    Text("Your account already has chat on another browser or app. Linking a new device to it comes in a later version: setting up here makes a new chat identity, and the people you chat with will see your safety number change. Your other chat devices are removed from your account: they stop getting messages, and what they hold cannot be read here.")
                    Toggle("I understand: start a new chat identity here", isOn: $ackOther).accessibilityIdentifier("chatSetupAckOther")
                }
            }
            Section {
                if let error { ErrorLine(message: error) }
                Button {
                    Task { await go() }
                } label: {
                    HStack {
                        Text(busy ? "Setting up (a few seconds)\u{2026}" : setup.step == .enter ? "Next" : "Set the passcode and start chat")
                        if busy { Spacer(); ProgressView() }
                    }
                }
                .disabled(busy || { if case .unknown = check { return true }; return false }())
                .accessibilityIdentifier("chatSetupGo")
            }
        }
        .hearthList()
        // the confirmation (or a problem with the first entry) is where the person looks next
        .onChange(of: setup.step) { _, _ in withAnimation { proxy.scrollTo("passcode", anchor: .top) } }
        .onChange(of: setup.error) { _, e in if e != nil { withAnimation { proxy.scrollTo("passcode", anchor: .top) } } }
        }
    }

    private func go() async {
        error = nil
        if setup.step == .enter { setup.next(); return }
        if !ack { error = String(localized: "Tick the box to say you understand that a forgotten passcode cannot be recovered."); return }
        if case .unknown = check { error = IdentityCheck.unknownWords; return }
        if existingIdentity && !ackOther { error = String(localized: "Tick \u{201C}I understand: start a new chat identity here\u{201D} first."); return }
        setup.next()
        guard setup.step == .ready else { return }
        busy = true
        defer { busy = false }
        let entry = setup.first
        do {
            try await chat.create(entry, window: window, wipeAfter: wipe,
                                  label: label.trimmingCharacters(in: .whitespaces).isEmpty ? chat.engine.deviceLabel : label,
                                  replaceExisting: existingIdentity && ackOther)
            setup.wipe()
        } catch {
            setup.back()
            self.error = chatWords(error)
        }
    }
}

struct WipePicker: View {
    @Binding var wipe: Int
    var body: some View {
        Picker("Erase chat on this phone after wrong passcodes", selection: $wipe) {
            Text("Never (wrong guesses only wait longer and longer)").tag(0)
            Text("After 5 wrong passcodes in a row").tag(5)
            Text("After 10").tag(10)
            Text("After 20").tag(20)
        }
        .pickerStyle(.navigationLink)
        .accessibilityIdentifier("chatWipe")
    }
}

/// The lock: the passcode of the kind set, the delays after wrong ones, and the way out (erase and start over).
struct ChatUnlockView: View {
    let chat: ChatModel
    @State private var entry = PasscodeEntry(kind: .pin, limits: .core)
    @State private var error: String?
    @State private var waitUntil: Date?
    @State private var wipeIn: UInt32 = 0
    @State private var busy = false
    @State private var confirmErase = false
    private let limits = PasscodeLimits.core

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                Image(systemName: "lock.fill").font(.system(size: 44)).foregroundStyle(Theme.tint).padding(.top, 20)
                Text("Chat is locked").font(.title2.bold()).accessibilityIdentifier("chatLocked")
                Text(why).font(.callout).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center)
                Text(chat.lockFacts.kind == .animals ? "Pick your animals in order." : chat.lockFacts.kind == .pin ? "Type your PIN." : "Type your passphrase.")
                    .font(.callout)
                PasscodeInput(entry: $entry, limits: limits, id: "unlock", onSubmit: { Task { await unlock() } })
                    .padding(.horizontal, entry.kind == .animals ? 12 : 24)
                    .textFieldStyle(.roundedBorder)
                if let error { ErrorLine(message: error) }
                if let until = waitUntil {
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        let left = until.timeIntervalSince(ctx.date)
                        if left > 0 {
                            Text("Try again in \(WaitWords.duration(ms: UInt64(left * 1000))).").font(.footnote).foregroundStyle(Theme.secondaryText)
                                .accessibilityIdentifier("chatWait")
                        }
                    }
                }
                if wipeIn > 0 {
                    Text("After \(wipeIn) more wrong passcodes, chat on this phone is erased.").font(.footnote).foregroundStyle(Theme.danger)
                }
                Button {
                    Task { await unlock() }
                } label: {
                    Text(busy ? "Unlocking\u{2026}" : "Unlock").frame(maxWidth: 260)
                }
                .buttonStyle(.borderedProminent).tint(Theme.accent)
                .disabled(busy || entry.isEmpty)
                .accessibilityIdentifier("chatUnlock")
                DisclosureGroup("Forgot the passcode?") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("The passcode is not kept anywhere: not by the realm, not by this phone. Without it the messages stored here cannot be read. You can erase chat on this phone and set it up again: you start with no history here, and the people you chat with see your safety number change.")
                            .font(.footnote)
                        Button("Erase chat on this phone and start over", role: .destructive) { confirmErase = true }
                            .accessibilityIdentifier("chatEraseStart")
                    }
                    .padding(.top, 6)
                }
                .padding(.horizontal, 24)
                .font(.footnote)
            }
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
            .padding(.bottom, 30)
        }
        .confirmationDialog("Erase chat on this phone?", isPresented: $confirmErase, titleVisibility: .visible) {
            Button("Erase", role: .destructive) { Task { await chat.forget() } }
        } message: {
            Text("Every message stored here is deleted, and this phone is removed from your chat devices -- at once, or as soon as the realm can be reached. This cannot be undone.")
        }
        .onAppear {
            entry = PasscodeEntry(kind: chat.lockFacts.kind, limits: limits)
            if chat.lockFacts.retryInMs > 0 { waitUntil = Date().addingTimeInterval(Double(chat.lockFacts.retryInMs) / 1000) }
        }
        .onChange(of: chat.lockFacts.kind) { _, k in entry = PasscodeEntry(kind: k, limits: limits) }
    }

    private var why: String {
        if chat.manualLock { return String(localized: "You locked chat.") }
        if chat.lockFacts.window == .everyOpen { return String(localized: "Chat asks for your passcode every time you open it, and always after the phone restarts.") }
        return String(localized: "Chat asks again after the phone restarted, or when your unlock time (\(chat.lockFacts.window.words)) is over.")
    }

    private func unlock() async {
        guard !busy, !entry.isEmpty else { return }
        busy = true
        defer { busy = false }
        error = nil
        do {
            try await chat.unlock(entry)
            entry.wipe()
        } catch ChatError.WrongPasscode(_, let retry, let w) {
            entry.wipe()
            error = String(localized: "That is not the passcode.")
            wipeIn = w
            if retry > 0 { waitUntil = Date().addingTimeInterval(Double(retry) / 1000) }
        } catch ChatError.TooSoon(let retry) {
            error = String(localized: "Too many wrong passcodes: wait a little.")
            waitUntil = Date().addingTimeInterval(Double(retry) / 1000)
        } catch {
            entry.wipe()
            self.error = chatWords(error)
        }
    }
}

/// Covers chat while the app is not in front (the app switcher's picture, a call's banner) and while the screen is
/// recorded or mirrored (`UIScreen.isCaptured`). A screenshot cannot be stopped on iOS: it is taken before an app hears.
struct ChatShield: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase
    @State private var captured = UIScreen.main.isCaptured
    func body(content: Content) -> some View {
        content
            .overlay {
                if scenePhase != .active || captured {
                    ZStack {
                        Rectangle().fill(.ultraThickMaterial)
                        VStack(spacing: 10) {
                            Image(systemName: "eye.slash").font(.system(size: 36))
                            Text(captured ? "Chat is hidden while the screen is recorded or shared." : "Chat is hidden while the app is in the background.")
                                .font(.callout).multilineTextAlignment(.center).padding(.horizontal, 30)
                        }
                        .foregroundStyle(Theme.secondaryText)
                    }
                    .ignoresSafeArea()
                    .accessibilityIdentifier("chatShield")
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIScreen.capturedDidChangeNotification)) { _ in
                captured = UIScreen.main.isCaptured
            }
    }
}

extension View {
    func chatShield() -> some View { modifier(ChatShield()) }
}
