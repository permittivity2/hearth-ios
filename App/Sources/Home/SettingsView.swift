import SwiftUI
import HearthAPI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var confirmSignOut = false
    @State private var notify = false
    @State private var lockOn = true
    @State private var cleared = false

    var body: some View {
        NavigationStack {
            List {
                Section("Account") {
                    LabeledContent("Address", value: model.account?.email ?? "--")
                    LabeledContent("Suite", value: model.baseDomain ?? "--")
                    if let v = model.index.hearthd { LabeledContent("Suite version", value: "hearthd \(v)") }
                    if let suite = model.api?.suite {
                        Link("Account page", destination: suite.accountBase)
                    }
                }
                .hearthRow()
                Section {
                    Toggle("Lock with \(model.lock.biometryName)", isOn: $lockOn)
                        .onChange(of: lockOn) { _, v in model.lock.enabled = v }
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
                    Text("iOS checks for new mail in the background when it sees fit -- not on a schedule; opening the app always checks.")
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
                    Button("Sign out", role: .destructive) { confirmSignOut = true }
                        .accessibilityIdentifier("signOutButton")
                }
                .hearthRow()
            }
            .hearthList()
            .navigationTitle("Settings")
            .confirmationDialog("Sign out? The app is disconnected from the suite and the copy on this device is removed.", isPresented: $confirmSignOut, titleVisibility: .visible) {
                Button("Sign out", role: .destructive) { Task { await model.signOut() } }
            }
            .onAppear {
                notify = model.notifyNewMail
                lockOn = model.lock.enabled
                model.refreshOutboxCount()
            }
        }
    }
}
