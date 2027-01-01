import SwiftUI
import HearthChat
import HearthChatKit

/// The passcode's field for its kind: the four words in a secure field (AutoFill offers what the password manager
/// saved; a secure field is not learned from by the keyboard), or the animal grid (ten, in More options).
struct PasscodeInput: View {
    @Binding var entry: PasscodeEntry
    let limits: PasscodeLimits
    var id: String = "passcode"
    var legend: String?
    var onSubmit: () -> Void = {}
    @State private var shown = false

    var body: some View {
        switch entry.kind {
        case .animals:
            AnimalGrid(picks: Binding(get: { entry.animals }, set: { entry.animals = $0 }), limits: limits, id: id, legend: legend)
        default:
            VStack(alignment: .leading, spacing: 6) {
                Group {
                    if shown { TextField("Your four words", text: $entry.text) } else { SecureField("Your four words", text: $entry.text) }
                }
                .textContentType(.password)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .onSubmit(onSubmit)
                .accessibilityIdentifier("\(id)-words")
                Toggle("Show what I type", isOn: $shown).font(.footnote).accessibilityIdentifier("\(id)-show")
            }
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
    @State private var entry = PasscodeEntry(kind: .words, limits: .core)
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
                Text(chat.lockFacts.kind == .animals ? "Pick your animals in order." : "Type your four words.")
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
                DisclosureGroup("Lost your four words?") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(StrictWords.lostBody).font(.footnote).accessibilityIdentifier("chatLostBody")
                        Text("The people you chat with see your safety number change.").font(.footnote)
                        Button(StrictWords.lostButton, role: .destructive) { confirmErase = true }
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
            var typed = entry
            if typed.kind == .words {
                // the core's own check of the shape: a word that is not on the list is no passcode, and no try is counted
                do { typed.text = try normalizePasscodeWords(text: typed.text) }
                catch { self.error = chatWords(error); return }
            }
            try await chat.unlock(typed)
            entry.wipe()
        } catch ChatError.WrongPasscode(_, let retry, let w) {
            entry.wipe()
            error = String(localized: "That is not your Hearth passcode.")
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
