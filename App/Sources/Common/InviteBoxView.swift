import SwiftUI
import HearthAPI

/// The invite box of the suite's pages, for the account on screen: a field whose placeholder says how many invites
/// are left ("You have 5 invites left") and an Invite button; frozen and grey, with the suite's reason, while the
/// account may not invite ("Invites open in 12 days"). The answer -- sent, or the refusal in the suite's words --
/// shows under it, and the count is asked again. Nothing shows on a suite without the box.
struct InviteField: View {
    @Environment(AppModel.self) private var model
    /// Inside the title's popover: the words above the field, a little more room.
    var inPopover = false
    @State private var address = ""
    @State private var sending = false
    @State private var outcome: InviteOutcome?
    @FocusState private var focused: Bool

    var body: some View {
        if let status = model.active?.invites {
            VStack(alignment: .leading, spacing: 6) {
                if inPopover {
                    Text("Invite someone").font(.headline)
                }
                HStack(spacing: 8) {
                    TextField(InviteBox.words(status), text: $address)
                        .textContentType(.emailAddress)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.send)
                        .focused($focused)
                        .onSubmit { send() }
                        .disabled(!status.open || sending)
                        .padding(.horizontal, 10).padding(.vertical, 7)
                        .background(Theme.cardRaised, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .accessibilityLabel(InviteBox.words(status))
                        .accessibilityIdentifier("inviteField")
                    Button {
                        send()
                    } label: {
                        if sending { ProgressView().controlSize(.small) } else { Text("Invite").bold() }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accent)
                    .disabled(!InviteBox.canSend(status, address: address) || sending)
                    .accessibilityIdentifier("inviteButton")
                }
                .opacity(status.open ? 1 : 0.55)
                if let outcome {
                    Label(outcome.words, systemImage: outcome.sent ? "checkmark.circle" : "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(outcome.sent ? Theme.secondaryText : Theme.danger)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(outcome.words)
                        .accessibilityIdentifier("inviteMessage")
                    if let link = outcome.link, let url = URL(string: link) {
                        ShareLink(item: url) { Label("Share the link", systemImage: "square.and.arrow.up") }.font(.footnote)
                    }
                } else if let why = InviteBox.sentence(status), inPopover || why != InviteBox.words(status) + "." {
                    Text(why).font(.footnote).foregroundStyle(Theme.secondaryText).accessibilityIdentifier("inviteReason")
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("inviteBox")
            .task(id: model.active?.id) { await model.loadInvites() }
        }
    }

    private func send() {
        guard let status = model.active?.invites, InviteBox.canSend(status, address: address), !sending else { return }
        let a = address
        sending = true
        Task {
            let o = await model.sendInvite(a)
            outcome = o
            if o.sent { address = ""; focused = false }
            sending = false
        }
    }
}

/// The box folded beside a screen's title (Drive, Notes, Search, Chat, Settings): an icon with the invites left
/// (grey while frozen) that opens the box in a popover.
struct InviteTitleControl: View {
    @Environment(AppModel.self) private var model
    /// With a title: the row is the title and the control, one button.
    var title: String? = nil
    @State private var open = false

    var body: some View {
        if let status = model.active?.invites {
            Button { open = true } label: {
                HStack(alignment: .center) {
                    if let title {
                        Text(title).font(.largeTitle.bold()).foregroundStyle(.primary).lineLimit(1)
                        Spacer(minLength: 8)
                    }
                    capsule(status)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(InviteBox.words(status))
            .accessibilityIdentifier("inviteTitleButton")
            .popover(isPresented: $open, arrowEdge: .top) {
                InviteField(inPopover: true)
                    .padding(16)
                    .frame(minWidth: 300, idealWidth: 340, maxWidth: 380)
                    .presentationCompactAdaptation(.popover)
                    .environment(model)
            }
            .task(id: model.active?.id) { await model.loadInvites() }
        }
    }

    private func capsule(_ status: InviteStatus) -> some View {
        HStack(spacing: 3) {
            Image(systemName: "person.badge.plus")
            if let n = InviteBox.badge(status) { Text(n).font(.subheadline.weight(.semibold)).monospacedDigit() }
        }
        .foregroundStyle(status.open ? Theme.tint : Theme.secondaryText)
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(Theme.cardRaised.opacity(status.open ? 1 : 0.6), in: Capsule())
    }
}

extension View {
    /// The screen's title with the folded invite box to its right: the title inline, the control at the bar's
    /// trailing end. With no box on the suite the title is the system's alone.
    func titleWithInvites(_ title: String, enabled: Bool) -> some View {
        modifier(TitleWithInvites(title: title, enabled: enabled))
    }
}

struct TitleWithInvites: ViewModifier {
    let title: String
    let enabled: Bool

    // (iOS 26's `.largeTitle` placement would put it beside the large title, but what it hosts is not in the
    // accessibility tree: VoiceOver and the UI tests cannot reach it. The inline title keeps it on the title's line.)
    func body(content: Content) -> some View {
        if enabled {
            content
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .topBarTrailing) { InviteTitleControl() } }
        } else {
            content
        }
    }
}
