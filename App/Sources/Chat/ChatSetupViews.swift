import SwiftUI
import HearthChat
import HearthChatKit

/// First use of chat on this phone: one sentence and one button. The phone makes its own key (`ChatDeviceKey`) and keeps it;
/// nobody types or saves anything (hearthd 0.148.0 / chat on the device key). The four words are the optional Vault's, later.

/// The reset screen (copy deck 9.5), once, for every account whose chat the realm has reset and for a store this phone cannot
/// open.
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

/// "Private chat": the sentence and the one button.
struct ChatSetupView: View {
    @Environment(AppModel.self) private var model
    let chat: ChatModel
    let check: IdentityCheck
    private var existingIdentity: Bool { check == .exists }
    @State private var ackOther = false
    @State private var busy = false
    @State private var error: String?

    private var realmName: String { model.active?.realmDisplayName ?? chat.baseDomain }

    var body: some View {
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
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Private chat").font(.title2.bold()).accessibilityIdentifier("chatSetupTitle")
                    Text("Only the people in a chat can read it. Not even \(realmName).")
                        .accessibilityIdentifier("chatSetupSentence")
                }
                .padding(.vertical, 4)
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
                    Task { await go() }
                } label: {
                    HStack {
                        Spacer()
                        Text(busy ? "Setting up (a few seconds)\u{2026}" : "Set up chat").font(.headline)
                        if busy { ProgressView().padding(.leading, 6) }
                        Spacer()
                    }
                }
                .buttonStyle(.borderedProminent).tint(Theme.accent)
                .disabled(busy || { if case .unknown = check { return true }; return false }())
                .listRowBackground(Color.clear)
                .accessibilityIdentifier("chatSetupGo")
            }
        }
        .hearthList()
    }

    private func go() async {
        guard !busy else { return }
        error = nil
        busy = true
        defer { busy = false }
        if case .unknown = check { error = IdentityCheck.unknownWords; return }
        if existingIdentity && !ackOther {
            error = String(localized: "Tick \u{201C}I understand: start a new chat identity here\u{201D} first."); return
        }
        do {
            try await chat.create(label: chat.engine.deviceLabel, replaceExisting: existingIdentity && ackOther)
        } catch { self.error = chatWords(error) }
    }
}
