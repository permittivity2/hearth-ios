import SwiftUI
import HearthAPI
import HearthAuth

/// Which suite, which address: from a connect link (opened or scanned) or typed; then the suite's own sign-in page.
struct OnboardingView: View {
    @Environment(AppModel.self) private var model
    @State private var domain = AppConfig.defaultBaseDomain
    @State private var email = ""
    @State private var scanning = false
    @FocusState private var focus: Field?
    enum Field { case domain, email }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(AppConfig.appName).font(.largeTitle.bold())
                    Text("Your mail, drive and notes, from your own suite.")
                        .foregroundStyle(Theme.secondaryText)
                }
                .padding(.top, 40)

                VStack(alignment: .leading, spacing: 14) {
                    Text("Your suite").font(.headline)
                    TextField("example.com", text: $domain)
                        .textContentType(.URL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focus, equals: .domain)
                        .padding(12)
                        .background(Theme.cardRaised, in: RoundedRectangle(cornerRadius: 10))
                        .accessibilityLabel("Suite domain")
                        .accessibilityIdentifier("domainField")
                    Text("Your address (optional)").font(.headline)
                    TextField("you@example.com", text: $email)
                        .textContentType(.username)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focus, equals: .email)
                        .padding(12)
                        .background(Theme.cardRaised, in: RoundedRectangle(cornerRadius: 10))
                        .accessibilityLabel("Your address")
                        .accessibilityIdentifier("emailField")
                    Text("You sign in on your suite's own page; the app never sees your password.")
                        .font(.footnote).foregroundStyle(Theme.secondaryText)
                }
                .card()

                DisclosureGroup("Sign-in sheet: \(model.signInMode == .private ? String(localized: "private") : String(localized: "shared with Safari"))") {
                    VStack(alignment: .leading, spacing: 8) {
                        Picker("Sign-in sheet", selection: Binding(get: { model.signInMode }, set: { model.signInMode = $0 })) {
                            Text("Private").tag(SignInMode.private)
                            Text("Shared with Safari").tag(SignInMode.safari)
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("onboardingSignInMode")
                        SignInModeFooter(mode: model.signInMode).font(.footnote).foregroundStyle(Theme.secondaryText)
                    }
                    .padding(.top, 8)
                }
                .font(.subheadline)
                .tint(Theme.tint)
                .accessibilityIdentifier("signInOptions")

                if let error = model.signInError { ErrorLine(message: error) }

                Button {
                    focus = nil
                    Task { await model.signIn(domain: domain, email: email.isEmpty ? nil : email) }
                } label: {
                    HStack {
                        if model.signingIn { ProgressView().tint(.white) }
                        Text("Sign in").bold()
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .disabled(model.signingIn || domain.trimmingCharacters(in: .whitespaces).isEmpty)
                .accessibilityIdentifier("signInButton")

                Button {
                    scanning = true
                } label: {
                    Label("Scan the QR code from your account page", systemImage: "qrcode.viewfinder")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("scanButton")

                Text("Or open the connect link from your welcome mail or your account page on this device.")
                    .font(.footnote).foregroundStyle(Theme.secondaryText)
            }
            .padding(.horizontal, 20)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.background)
        .sheet(isPresented: $scanning) {
            QRScannerSheet { text in
                scanning = false
                if let link = ConnectLink.parse(text: text) { model.connect = link }
                else { model.signInError = String(localized: "That QR code is not a suite's connect link.") }
            }
        }
        .onChange(of: model.connect, initial: true) { _, link in
            guard let link else { return }
            domain = link.baseDomain
            if let e = link.email { email = e }
        }
    }
}
