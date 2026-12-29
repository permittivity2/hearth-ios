import SwiftUI
import HearthAPI

/// The compose's From menu: the addresses the account may write from (`mail-identities`), searchable when the list is
/// long (an account may hold well over a thousand aliases: a lazy list, never one giant menu), and "Use another
/// address" for one typed by hand -- any address at the account's own domain (a masked address made up on the spot)
/// or at a catch-all of its, or a listed one. The suite has the last word: `mail-send` refuses anything else in a
/// sentence, which the compose shows as it is. The choice is the draft's only.
struct FromPicker: View {
    let identities: MailIdentities?
    /// Several accounts attached: which one these are.
    let accountLabel: String?
    let current: String?
    let onChosen: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var other = ""
    @FocusState private var otherFocused: Bool

    static let searchFrom = 8

    private var items: [MailIdentity] { identities?.items ?? [] }
    private var shown: [MailIdentity] { ReplyFrom.filter(items, search) }
    private var typed: String { other.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var ownDomain: String? {
        (identities?.ownDomain ?? items.first { $0.kind == "own-domain-pattern" }?.address).map { String($0.dropFirst(2)) }
    }

    var body: some View {
        NavigationStack {
            searchableIfLong(
                List {
                    Section {
                        TextField(ownDomain.map { "name@\($0)" } ?? String(localized: "an address of yours"), text: $other)
                            .keyboardType(.emailAddress)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($otherFocused)
                            .submitLabel(.done)
                            .onSubmit { use(typed) }
                            .accessibilityIdentifier("fromOtherField")
                        if !typed.isEmpty {
                            Text(otherNote).font(.footnote).foregroundStyle(Theme.secondaryText)
                                .accessibilityIdentifier("fromOtherNote")
                        }
                        Button { use(typed) } label: {
                            Label(typed.isEmpty ? String(localized: "Use this address") : String(localized: "Use \(typed)"), systemImage: "at")
                        }
                        .disabled(!ReplyFrom.looksLikeAddress(typed))
                        .accessibilityIdentifier("fromOtherUse")
                    } header: {
                        Text("Use another address")
                    } footer: {
                        if let d = ownDomain { Text("Any address at \(d) reaches you: make one up for this message.") }
                    }
                    .hearthRow()
                    Section {
                        ForEach(shown) { item in row(item) }
                        if shown.isEmpty {
                            Text(items.isEmpty ? String(localized: "The suite has not listed your addresses yet.") : String(localized: "None of your addresses holds \"\(search)\"."))
                                .font(.footnote).foregroundStyle(Theme.secondaryText)
                        }
                    } header: {
                        Text(search.isEmpty ? String(localized: "Your addresses (\(items.count))") : String(localized: "\(shown.count) of \(items.count)"))
                    }
                    .hearthRow()
                }
                .hearthList()
                .accessibilityIdentifier("fromList")
            )
            .navigationTitle(accountLabel.map { String(localized: "From \($0)") } ?? String(localized: "From"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }

    @ViewBuilder private func searchableIfLong<V: View>(_ v: V) -> some View {
        if items.count > Self.searchFrom {
            v.searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: Text("Search your addresses"))
        } else {
            v
        }
    }

    @ViewBuilder private func row(_ item: MailIdentity) -> some View {
        if let address = item.identity {
            Button { use(address) } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(address).lineLimit(1).truncationMode(.middle).foregroundStyle(.primary)
                        if let n = item.note, !n.isEmpty { Text(n).font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(2) }
                    }
                    Spacer()
                    if address.lowercased() == current?.lowercased() { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
                }
            }
            .accessibilityIdentifier("fromRow-\(address.lowercased())")
        } else if let d = item.patternDomain {
            // a pattern: any address there may be typed
            Button {
                other = "@\(d)"
                otherFocused = true
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.address).foregroundStyle(.primary)
                    Text(item.note ?? String(localized: "any address at \(d)")).font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(2)
                    Text("Tap to type one").font(.caption2).foregroundStyle(Theme.accent)
                }
            }
            .accessibilityIdentifier("fromRow-\(item.address.lowercased())")
        }
    }

    private var otherNote: String {
        guard ReplyFrom.looksLikeAddress(typed) else { return String(localized: "Not a whole address yet.") }
        if let ids = identities, ReplyFrom.matches(typed, ids) { return String(localized: "One of your addresses.") }
        return String(localized: "Not in your list: the suite may refuse it when you send.")
    }

    private func use(_ address: String) {
        guard ReplyFrom.looksLikeAddress(address) else { return }
        onChosen(address)
        dismiss()
    }
}
