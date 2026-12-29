import SwiftUI
import SafariServices
import HearthAPI
import HearthCache

/// What a footer link of the suite opens in the app.
struct FooterSheet: Identifiable {
    enum Kind { case block, calendar, web }
    let id = UUID()
    let kind: Kind
    let url: URL
    let message: MailMessage
}

/// The click-to-block link, in the app: the addresses of the account this message came to (the masked one first),
/// each blocked with one tap through the API (`block-address`) -- what the suite's page offers, with no browser.
struct BlockFromMessageSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let message: MailMessage
    let link: URL
    @State private var blocked: [String: String] = [:]
    @State private var error: String?
    @State private var working: String?
    @State private var web = false

    var body: some View {
        let ctx = model.active
        let addresses = FooterLink.blockable(message, identities: ctx?.fromIdentities, own: ctx?.address)
        NavigationStack {
            List {
                Section {
                    if addresses.isEmpty {
                        Text("This message came to your own address only: there is nothing to block here.").foregroundStyle(Theme.secondaryText)
                    }
                    ForEach(addresses, id: \.self) { a in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(a).lineLimit(1).truncationMode(.middle)
                                if let words = blocked[a.lowercased()] { Text(words).font(.caption).foregroundStyle(Theme.secondaryText) }
                            }
                            Spacer()
                            if working == a { ProgressView() }
                            else if blocked[a.lowercased()] == nil {
                                Button("Block") { Task { await block(a) } }.buttonStyle(.borderedProminent)
                                    .accessibilityIdentifier("footerBlock-\(a.lowercased())")
                            } else {
                                Image(systemName: "hand.raised.fill").foregroundStyle(Theme.danger).accessibilityLabel("Blocked")
                            }
                        }
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("footerAddress-\(a.lowercased())")
                    }
                    if let error { ErrorLine(message: error).accessibilityIdentifier("footerBlockError") }
                } header: { Text("This message came to") } footer: {
                    Text("Blocking refuses all mail to that address from now on; your other addresses keep working. Unblock it any time in Settings › Blocked addresses.")
                }
                .hearthRow()
                Section {
                    NavigationLink { BlockedAddressesView() } label: { Label("Blocked addresses", systemImage: "hand.raised") }
                    Button { web = true } label: { Label("Open the suite's page for this link", systemImage: "safari") }
                }
                .hearthRow()
            }
            .hearthList()
            .navigationTitle("Block an address")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(isPresented: $web) { SafariSheet(url: link).ignoresSafeArea() }
        }
    }

    private func block(_ a: String) async {
        guard let api = model.api else { return }
        working = a; defer { working = nil }
        do {
            let r = try await api.blockAddress(a)
            blocked[a.lowercased()] = r.how == "already" ? String(localized: "blocked already") : String(localized: "blocked: mail to it is refused from now on")
            error = nil
        } catch { self.error = shownMessage(error) }
    }
}

/// "Add this to your calendar", in the app: a new event filled in from the message (its subject, who sent it, the
/// text's start) saved with the calendar's own ability; the suite's page (with its AI proposal) one tap away.
struct AddToCalendarSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let message: MailMessage
    let link: URL
    @State private var cm = CalendarModel()
    @State private var editing: EventEditTarget?
    @State private var web = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(message.subject ?? String(localized: "(no subject)")).font(.headline)
                        Text(message.from ?? "").font(.caption).foregroundStyle(Theme.secondaryText)
                    }
                    if model.index.hasCalendar {
                        Button { editing = target } label: { Label("Make an event from this message", systemImage: "calendar.badge.plus") }
                            .accessibilityIdentifier("footerMakeEvent")
                    }
                    Button { web = true } label: { Label("Open the suite's page (its AI can propose the event)", systemImage: "safari") }
                        .accessibilityIdentifier("footerCalendarPage")
                    if let n = cm.notice { Text(n).font(.footnote).foregroundStyle(Theme.secondaryText) }
                } footer: { Text("The event is made in your calendar with the subject as its title; set the day and time before saving.") }
                .hearthRow()
            }
            .hearthList()
            .navigationTitle("Add to calendar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(item: $editing, onDismiss: { if cm.tick > 0 { dismiss() } }) { EventEditor(target: $0, cm: cm) }
            .sheet(isPresented: $web) { SafariSheet(url: link).ignoresSafeArea() }
            .task { await cm.loadCalendars(model) }
        }
    }

    private var target: EventEditTarget {
        var t = EventEditTarget(newOn: Calendar.current.startOfDay(for: Date()))
        t.title = message.subject ?? ""
        let excerpt = String((message.text ?? "").prefix(600))
        t.notes = [message.from.map { String(localized: "From: \($0)") }, excerpt.isEmpty ? nil : excerpt].compactMap { $0 }.joined(separator: "\n\n")
        return t
    }
}

/// A page of the suite in the app's own web sheet (SFSafariViewController): never the Safari app.
struct SafariSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> SFSafariViewController {
        let c = SFSafariViewController(url: url)
        c.dismissButtonStyle = .done
        return c
    }
    func updateUIViewController(_ c: SFSafariViewController, context: Context) {}
}
