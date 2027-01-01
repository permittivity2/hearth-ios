import SwiftUI
import UIKit
import CoreImage
import CoreImage.CIFilterBuiltins
import HearthChat
import HearthChatKit

/// Chat release 1, the strict setup (copy deck 9.1): Hearth makes the passcode -- four words from the core's generator --
/// and the person saves them, types them once, and chat is ready. Hearth keeps the words nowhere: not in Notes, not on
/// the realm, not in a backup, not in this phone's Keychain; they live in this view's state until the setup ends.

/// The reset screen (copy deck 9.5), once, for every account that had chat in the alpha and after a relay reset.
struct ChatResetView: View {
    let chat: ChatModel
    var body: some View {
        VStack(spacing: 18) {
            Spacer()
            Image(systemName: "arrow.counterclockwise.circle").font(.system(size: 52)).foregroundStyle(Theme.tint)
            Text(StrictWords.resetBody).font(.title3.weight(.semibold)).multilineTextAlignment(.center)
                .accessibilityIdentifier("chatReset")
            Button { Task { await chat.startSetupAfterReset() } } label: {
                Text(StrictWords.resetButton).frame(maxWidth: 280)
            }
            .buttonStyle(.borderedProminent).tint(Theme.accent)
            .accessibilityIdentifier("chatResetGo")
            #if DEBUG
            if TestHooks.arguments.contains("-HearthDemoChatProbe") {
                Text(ChatLocalProbe.summary(account: chat.accountId)).font(.caption2).accessibilityIdentifier("chatResetProbe")
            }
            #endif
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity)
    }
}

/// "Chat is ready" (step 3).
struct ChatReadyView: View {
    let chat: ChatModel
    var body: some View {
        VStack(spacing: 18) {
            Spacer()
            Image(systemName: "checkmark.seal.fill").font(.system(size: 52)).foregroundStyle(Theme.tint)
            Text(StrictWords.threeTitle).font(.title2.bold()).accessibilityIdentifier("chatReady")
            // the deck's body promises Face ID, which is a later release: what is true now
            Text("Type your four words to open chat again, as often as you chose.")
                .font(.callout).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center)
            Button { chat.justSetUp = false } label: { Text("Open chat").frame(maxWidth: 280) }
                .buttonStyle(.borderedProminent).tint(Theme.accent)
                .accessibilityIdentifier("chatReadyDone")
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity)
    }
}

/// First use on this phone: the three steps. Everything the person typed or was shown is wiped from the view's state
/// when the setup ends.
struct ChatSetupView: View {
    let chat: ChatModel
    let check: IdentityCheck
    private var existingIdentity: Bool { check == .exists }
    @State private var strict: StrictSetup?
    @State private var genError: String?
    @State private var animalMode = false
    @State private var animals = PasscodeSetup(kind: .animals, limits: .core)
    @State private var window: UnlockWindowChoice = .everyOpen
    @State private var wipe = 0
    @State private var label = ChatDeviceLabel.suggested(isPad: UIDevice.current.userInterfaceIdiom == .pad)
    @State private var ackOther = false
    @State private var busy = false
    @State private var error: String?
    @State private var showTyped = false
    @State private var saveNote: String?
    @State private var optionsOpen = false
    private let limits = PasscodeLimits.core

    var body: some View {
        ScrollViewReader { proxy in
        Form {
            if case .unknown(let why) = check {
                Section {
                    ErrorLine(message: IdentityCheck.unknownWords).accessibilityIdentifier("chatSetupUnknown")
                    Text("The realm answered: \(why)").font(.footnote).foregroundStyle(Theme.secondaryText)
                        .accessibilityIdentifier("chatSetupUnknownWhy")
                    Text("Setting chat up here would replace a chat identity your account may have elsewhere, so it waits until the realm answers.")
                        .font(.footnote).foregroundStyle(Theme.secondaryText)
                    Button("Check again") { Task { await chat.checkIdentityAgain() } }.accessibilityIdentifier("chatSetupCheckAgain")
                }
            }
            if chat.pendingRemovals > 0 {
                Section {
                    Text("A chat device of this phone from before is still listed on your account; it is removed as soon as the realm answers.")
                        .font(.footnote).accessibilityIdentifier("chatPendingRemoval")
                }
            }
            if animalMode { animalsSteps } else if let s = strict {
                if s.step == .show { stepOne(s) } else { stepTwo(s) }
            } else if let genError {
                Section { ErrorLine(message: genError) }
            }
        }
        .hearthList()
        // "I saved them" stays in view whatever the text size: pinned above the tab bar, the form scrolls behind it
        .safeAreaInset(edge: .bottom) {
            if !animalMode, let s = strict, s.step == .show {
                Button { strict?.saved() } label: { Text(StrictWords.oneNext).frame(maxWidth: .infinity).padding(.vertical, 4) }
                    .buttonStyle(.borderedProminent).tint(Theme.accent)
                    // the realm could not say whether the account has chat elsewhere: nothing is set up until it does
                    .disabled({ if case .unknown = check { return true }; return false }())
                    .padding(.horizontal, 20).padding(.vertical, 10)
                    .background(.bar)
                    .accessibilityIdentifier("strictSaved")
            }
        }
        .onAppear { if strict == nil && !animalMode { generate() } }
        // the confirmation (or a problem) is where the person looks next
        .onChange(of: animals.step) { _, _ in withAnimation { proxy.scrollTo("animalsTop", anchor: .top) } }
        .onChange(of: animals.error) { _, e in if e != nil { withAnimation { proxy.scrollTo("animalsTop", anchor: .top) } } }
        }
    }

    private func generate() {
        do { strict = StrictSetup(words: try generatePasscodeWords()); genError = nil }
        catch { genError = chatWords(error) }
    }

    // MARK: step 1: the words

    @ViewBuilder
    private func stepOne(_ s: StrictSetup) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text(StrictWords.oneTitle).font(.title2.bold()).accessibilityIdentifier("strictStep1")
                Text(StrictWords.oneBody).accessibilityIdentifier("strictBody")
            }
            WordsCard(words: s.words, revealed: s.revealed)
            Button(s.revealed ? "Hide the words" : "Show the words") { strict?.revealed.toggle() }
                .accessibilityIdentifier("strictToggle")
        }
        Section {
            Button { savePasswordManager(s) } label: { Label(StrictWords.oneSave, systemImage: "key.fill") }
                .accessibilityIdentifier("strictSave")
            if let saveNote { Text(saveNote).font(.footnote).foregroundStyle(Theme.secondaryText).accessibilityIdentifier("strictSaveNote") }
            Button { printSheet(s) } label: { Label(StrictWords.onePrint, systemImage: "printer") }
                .accessibilityIdentifier("strictPrint")
        }
        Section {} footer: {
            Text("Hearth keeps these words nowhere: not in Hearth Notes, not on \(chat.baseDomain), not in a backup. Each phone or browser you use is a device of its own.")
        }
        Section {
            DisclosureGroup("More options") {
                Text("Instead of four words you can pick ten animals in order. Words are easier to keep in a password manager.")
                    .font(.footnote).foregroundStyle(Theme.secondaryText)
                Button("Use ten animals instead") { switchToAnimals() }.accessibilityIdentifier("strictAnimals")
            }
        }
        Section {
            Text(StrictWords.lostBody).font(.footnote).foregroundStyle(Theme.secondaryText).accessibilityIdentifier("strictLost")
        }
    }

    // MARK: step 2: type them once

    @ViewBuilder
    private func stepTwo(_ s: StrictSetup) -> some View {
        Section {
            Text(StrictWords.twoTitle).font(.title2.bold()).accessibilityIdentifier("strictStep2")
            Text(StrictWords.twoBody)
            typedField
            Toggle("Show what I type", isOn: $showTyped).accessibilityIdentifier("strictShowTyped")
            if let e = s.error { ErrorLine(message: e).accessibilityIdentifier("strictError") }
            Button("Look at the words again") { strict?.lookAgain(); error = nil }.font(.footnote).accessibilityIdentifier("strictBack")
        }
        optionsAndGo(ready: !(strict?.typed.isEmpty ?? true)) { try await finishWords() }
    }

    private var typedField: some View {
        Group {
            if showTyped {
                TextField("Your four words", text: typedBinding)
            } else {
                SecureField("Your four words", text: typedBinding)
            }
        }
        .textContentType(.password)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .submitLabel(.go)
        .accessibilityIdentifier("strictTyped")
    }

    private var typedBinding: Binding<String> {
        Binding(get: { strict?.typed ?? "" }, set: { strict?.typed = $0 })
    }

    // MARK: the ten animals (More options)

    @ViewBuilder
    private var animalsSteps: some View {
        Section {
            Text("Ten animals").font(.title2.bold()).accessibilityIdentifier("strictAnimalsTitle")
            Text(animals.step == .enter ? "Pick \(limits.minAnimals) animals, in an order you will remember. Hearth cannot reset them." : "Pick the same animals again, in the same order (the grid is shuffled).")
                .accessibilityIdentifier("strictAnimalsBody")
            PasscodeInput(entry: animals.step == .enter ? Binding(get: { animals.first }, set: { v in animals.edit { $0 = v } }) : $animals.second,
                          limits: limits, id: animals.step == .enter ? "setup" : "confirm")
            if let e = animals.error { ErrorLine(message: e) }
            if animals.step != .enter { Button("Start again") { animals.back() }.font(.footnote) }
            Button("Use four words instead") { animalMode = false; animals.wipe(); error = nil; if strict == nil { generate() } }
                .font(.footnote).accessibilityIdentifier("strictWordsInstead")
        }
        .id("animalsTop")
        optionsAndGo(ready: true, title: animals.step == .enter ? String(localized: "Next") : nil) { try await finishAnimals() }
    }

    private func switchToAnimals() {
        strict?.wipe(); strict = nil
        animals = PasscodeSetup(kind: .animals, limits: limits)
        animalMode = true
    }

    // MARK: the options and the button

    @ViewBuilder
    private func optionsAndGo(ready: Bool, title: String? = nil, _ action: @escaping () async throws -> Void) -> some View {
        Section {
            DisclosureGroup("Options for this phone", isExpanded: $optionsOpen) {
                TextField("Name of this phone", text: $label).accessibilityIdentifier("chatSetupLabel")
                Text("The people you chat with see it as one of your devices.").font(.footnote).foregroundStyle(Theme.secondaryText)
                Picker("Ask for the passcode", selection: $window) {
                    ForEach(UnlockWindowChoice.allCases) { Text($0.label).tag($0) }
                }
                .accessibilityIdentifier("chatSetupWindow")
                Text("Always after the phone restarts, whatever you choose here.").font(.footnote).foregroundStyle(Theme.secondaryText)
                WipePicker(wipe: $wipe)
            }
        }
        if existingIdentity {
            Section {
                Text("Your account already has chat on another browser or app. Linking a new device to it comes in a later version: setting up here makes a new chat identity, and the people you chat with will see your safety number change. Your other chat devices are removed from your account: they stop getting messages, and what they hold cannot be read here.")
                Toggle("I understand: start a new chat identity here", isOn: $ackOther).accessibilityIdentifier("chatSetupAckOther")
            }
        }
        Section {
            if let error { ErrorLine(message: error) }
            Button {
                Task {
                    error = nil
                    busy = true
                    defer { busy = false }
                    do { try await action() } catch { self.error = chatWords(error) }
                }
            } label: {
                HStack {
                    Text(busy ? "Setting up (a few seconds)\u{2026}" : (title ?? String(localized: "Set up chat")))
                    if busy { Spacer(); ProgressView() }
                }
            }
            .disabled(busy || !ready || { if case .unknown = check { return true }; return false }())
            .accessibilityIdentifier("chatSetupGo")
        }
    }

    private func finishWords() async throws {
        guard var s = strict else { return }
        if case .unknown = check { throw ChatProblem(IdentityCheck.unknownWords) }
        if existingIdentity && !ackOther { throw ChatProblem(String(localized: "Tick \u{201C}I understand: start a new chat identity here\u{201D} first.")) }
        guard s.check(normalize: { try normalizePasscodeWords(text: $0) }) else { strict = s; return }
        var entry = PasscodeEntry(kind: .words, limits: limits)
        entry.text = s.line
        do {
            try await chat.create(entry, window: window, wipeAfter: wipe, label: deviceName, replaceExisting: existingIdentity && ackOther)
            s.wipe(); strict = nil; entry.wipe()
        } catch {
            s.lookAgain(); strict = s
            throw error
        }
    }

    private func finishAnimals() async throws {
        if animals.step == .enter { animals.next(); return }
        if case .unknown = check { throw ChatProblem(IdentityCheck.unknownWords) }
        if existingIdentity && !ackOther { throw ChatProblem(String(localized: "Tick \u{201C}I understand: start a new chat identity here\u{201D} first.")) }
        animals.next()
        guard animals.step == .ready else { return }
        let entry = animals.first
        do {
            try await chat.create(entry, window: window, wipeAfter: wipe, label: deviceName, replaceExisting: existingIdentity && ackOther)
            animals.wipe()
        } catch {
            animals.back()
            throw error
        }
    }

    private var deviceName: String { label.trimmingCharacters(in: .whitespaces).isEmpty ? chat.engine.deviceLabel : label }

    // MARK: save, print

    /// iOS has no call that adds an entry to the Passwords app: AutoFill saves only what a sign-in form submits. So the
    /// button puts the words on this phone's clipboard (never to other devices, gone after two minutes) and opens the
    /// Passwords app, where the person pastes them into a new entry. The words are copied from the screen's own state.
    private func savePasswordManager(_ s: StrictSetup) {
        let item: [String: Any] = ["public.utf8-plain-text": s.line]
        UIPasteboard.general.setItems([item], options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
        saveNote = String(localized: "Copied for two minutes, for this phone only. Paste the words into a new entry in your password manager.")
        if let url = URL(string: "passwords://") { UIApplication.shared.open(url) }
    }

    private func printSheet(_ s: StrictSetup) {
        let date = Date.now.formatted(date: .long, time: .omitted)
        guard let sheet = try? recoverySheet(words: s.words, address: chat.address, date: date) else { return }
        RecoverySheetPrinter.present(sheet)
    }
}

/// The four words, large, one tap away from hidden.
struct WordsCard: View {
    let words: [String]
    let revealed: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(words.enumerated()), id: \.offset) { i, w in
                HStack(spacing: 12) {
                    Text("\(i + 1)").font(.callout.monospacedDigit()).foregroundStyle(Theme.secondaryText).frame(width: 22, alignment: .trailing)
                    Text(revealed ? w : String(repeating: "\u{2022}", count: max(5, w.count)))
                        .font(.system(.title2, design: .rounded).weight(.semibold))
                        .minimumScaleFactor(0.6).lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
        // one element for VoiceOver and the tests: the words in order while shown, nothing while hidden
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(revealed ? words.joined(separator: " ") : String(localized: "The four words are hidden."))
        .accessibilityIdentifier("strictWords")
    }
}

// MARK: the recovery sheet

enum RecoverySheetPrinter {
    /// A page (US Letter) with the title, the four words large, the same words as a QR code (the core's payload), the
    /// warning and the date and address -- printed through the system's print sheet (which also saves a PDF through
    /// Share). Made in memory; no file of it is written by the app.
    static func pdf(_ sheet: RecoverySheet) -> Data {
        let page = CGRect(x: 0, y: 0, width: 612, height: 792)
        let r = UIGraphicsPDFRenderer(bounds: page)
        return r.pdfData { ctx in
            ctx.beginPage()
            func draw(_ text: String, _ y: CGFloat, _ font: UIFont, color: UIColor = .black, align: NSTextAlignment = .left) -> CGFloat {
                let p = NSMutableParagraphStyle(); p.alignment = align
                let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: p]
                let rect = CGRect(x: 56, y: y, width: page.width - 112, height: 400)
                let b = (text as NSString).boundingRect(with: rect.size, options: .usesLineFragmentOrigin, attributes: attrs, context: nil)
                (text as NSString).draw(in: CGRect(x: rect.minX, y: y, width: rect.width, height: b.height), withAttributes: attrs)
                return y + b.height
            }
            var y: CGFloat = 64
            y = draw(sheet.title, y, .boldSystemFont(ofSize: 26)) + 28
            for (i, w) in sheet.words.enumerated() {
                y = draw("\(i + 1).  \(w)", y, UIFont.monospacedSystemFont(ofSize: 32, weight: .semibold)) + 8
            }
            y += 24
            if let qr = qrImage(sheet.qrPayload, side: 200) { qr.draw(in: CGRect(x: 56, y: y, width: 200, height: 200)) }
            y += 224
            y = draw(sheet.warning, y, .systemFont(ofSize: 15)) + 14
            _ = draw(sheet.madeOn, y, .systemFont(ofSize: 13), color: .darkGray)
        }
    }

    /// The payload as a QR code (CoreImage's generator), scaled without smoothing.
    static func qrImage(_ payload: String, side: CGFloat) -> UIImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(payload.utf8)
        f.correctionLevel = "M"
        guard let out = f.outputImage else { return nil }
        let scale = max(1, floor(side / out.extent.width))
        let scaled = out.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = CIContext().createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg, scale: 1, orientation: .up)
    }

    @MainActor
    static func present(_ sheet: RecoverySheet) {
        let data = pdf(sheet)
        let pc = UIPrintInteractionController.shared
        let info = UIPrintInfo(dictionary: nil)
        info.outputType = .general
        info.jobName = sheet.title
        pc.printInfo = info
        pc.printingItem = data
        if UIDevice.current.userInterfaceIdiom == .pad, let v = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first {
            pc.present(from: CGRect(x: v.bounds.midX, y: v.bounds.midY, width: 1, height: 1), in: v, animated: true, completionHandler: nil)
        } else {
            pc.present(animated: true, completionHandler: nil)
        }
    }
}
