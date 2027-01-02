import SwiftUI
import HearthEntry
import HearthChatKit

/// What the person types or picks for one Entry Code, in the screens of this folder.
struct EntryInput: Equatable {
    var text = ""
    var picks: [String] = []
    mutating func wipe() { text = ""; picks = [] }
    func problem(_ kind: EntryKind) -> String? { EntryRules.problem(kind: kind, text: text, picks: picks) }
    var isEmpty: Bool { text.isEmpty && picks.isEmpty }
}

/// One entry of a kind: typed characters in a secure field, or the grid of 24 pictures. `id` prefixes the accessibility ids.
struct EntryEntryField: View {
    let kind: EntryKind
    @Binding var input: EntryInput
    var id: String
    var onSubmit: () -> Void = {}
    @State private var shown = false

    var body: some View {
        if kind.pictures {
            EntryPictureGrid(kind: kind, picks: $input.picks, id: id)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Group {
                    if shown { TextField("Entry Code", text: $input.text) } else { SecureField("Entry Code", text: $input.text) }
                }
                .textContentType(.oneTimeCode)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .onSubmit(onSubmit)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("\(id)-text")
                Toggle("Show what I type", isOn: $shown).font(.footnote).accessibilityIdentifier("\(id)-show")
            }
        }
    }
}

/// The grid of 24 pictures: animals (the chat grid's drawings), cars and things that go, foods (emoji). Picked in order, a
/// picture may be picked again; the grid's order is fixed. Nothing marks a picked tile -- a neighbour could read it --
/// the picks show as dots, and "Show my picks" names them for as long as the person wants to see them. Every tile has a
/// spoken name for VoiceOver.
struct EntryPictureGrid: View {
    let kind: EntryKind
    @Binding var picks: [String]
    var id: String
    @State private var showPicks = false

    private var names: [String] { EntryPictures.names(kind) }
    private let columns = [GridItem(.adaptive(minimum: 72, maximum: 110), spacing: 10)]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(names, id: \.self) { n in
                    Button { if picks.count < EntryRules.maxPictures { picks.append(n) } } label: {
                        tile(n)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(EntryPictures.label(n))
                    .accessibilityIdentifier("\(id)-pic-\(n)")
                }
            }
            HStack(spacing: 6) {
                ForEach(0..<EntryRules.maxPictures, id: \.self) { i in
                    Circle().fill(i < picks.count ? Theme.tint : Color.clear)
                        .overlay(Circle().stroke(Theme.secondaryText.opacity(0.6), lineWidth: 1))
                        .frame(width: 12, height: 12)
                }
                Spacer()
                Button { if !picks.isEmpty { picks.removeLast() } } label: { Image(systemName: "delete.left") }
                    .accessibilityLabel("Take back the last picture").accessibilityIdentifier("\(id)-back")
                    .disabled(picks.isEmpty)
                Button("Clear") { picks = [] }.font(.footnote).disabled(picks.isEmpty).accessibilityIdentifier("\(id)-clear")
            }
            .accessibilityElement(children: .contain)
            Text("\(picks.count) picked").font(.footnote).foregroundStyle(Theme.secondaryText)
                .accessibilityIdentifier("\(id)-count")
            Toggle("Show my picks", isOn: $showPicks).font(.footnote).accessibilityIdentifier("\(id)-showpicks")
            if showPicks && !picks.isEmpty {
                Text(picks.map(EntryPictures.label).joined(separator: ", ")).font(.footnote)
                    .accessibilityIdentifier("\(id)-picks")
            }
        }
    }

    @ViewBuilder
    private func tile(_ n: String) -> some View {
        ZStack {
            if kind == .animals {
                AnimalIcon(name: n, size: 64)
            } else {
                RoundedRectangle(cornerRadius: 10).fill(Theme.cardRaised)
                Text(EntryPictures.glyph(kind, n) ?? "?").font(.system(size: 38))
            }
        }
        .frame(minWidth: 64, minHeight: 64)
        .frame(maxWidth: .infinity)
        .aspectRatio(1, contentMode: .fit)
        .contentShape(Rectangle())
    }
}

/// The four kinds as an even 2 x 2 of equal buttons.
struct EntryKindChooser: View {
    let onPick: (EntryKind) -> Void
    var body: some View {
        Grid(horizontalSpacing: 12, verticalSpacing: 12) {
            GridRow { button(.text); button(.animals) }
            GridRow { button(.cars); button(.foods) }
        }
    }
    private func button(_ k: EntryKind) -> some View {
        Button { onPick(k) } label: {
            VStack(spacing: 6) {
                Image(systemName: icon(k)).font(.title2)
                Text(k.label).font(.callout.weight(.semibold)).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, minHeight: 88)
        }
        .buttonStyle(.bordered).tint(Theme.accent)
        .accessibilityIdentifier("entryKind-\(k.rawValue)")
    }
    private func icon(_ k: EntryKind) -> String {
        switch k { case .text: "textformat.abc"; case .animals: "pawprint.fill"; case .cars: "car.fill"; case .foods: "fork.knife" }
    }
}

/// "Try again in 9 min 40 s", repainted every second.
struct EntryCountdown: View {
    let gate: EntryGate
    var onDone: () -> Void = {}
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let left = gate.remainingMs()
            if left > 0 {
                Text("Try again in \(WrongCodeWait.say(left)).").font(.callout).foregroundStyle(Theme.secondaryText)
                    .accessibilityIdentifier("entryWait")
            }
        }
    }
}

/// The hidden lock: a long press (0.8 s) on the top of the screen, in the middle of the navigation bar where the title is, locks
/// the app at once. It is one recognizer on each window of the app, so it works on every screen, large titles and inline
/// ones alike; it never cancels a touch (`cancelsTouchesInView = false`) and never begins on a control (a button, a field, a
/// switch), so the bar's own buttons keep working. Never labelled; Settings > Entry Code says where it is, in one sentence.
final class HiddenLockRecognizer: UILongPressGestureRecognizer, UIGestureRecognizerDelegate {
    private let onLock: () -> Void

    init(onLock: @escaping () -> Void) {
        self.onLock = onLock
        super.init(target: nil, action: nil)
        addTarget(self, action: #selector(fired))
        minimumPressDuration = 0.8
        allowableMovement = 14
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }

    @objc private func fired() { if state == .began { onLock() } }

    /// The title zone of a window: the bar's height under the status bar, the middle 40 % of its width.
    static func zone(in window: UIWindow) -> CGRect {
        let top = window.safeAreaInsets.top
        return CGRect(x: window.bounds.width * 0.30, y: 0, width: window.bounds.width * 0.40, height: top + 56)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let w = view as? UIWindow, Self.zone(in: w).contains(touch.location(in: w)) else { return false }
        var v: UIView? = touch.view
        while let x = v {
            // iOS 26 makes the navigation bar's title a control of its own (`_UINavigationBarTitleControl`): that IS the
            // place to press, not a button to leave alone
            if x is UIControl && !String(describing: type(of: x)).contains("NavigationBarTitle") { return false }
            if x is UITextField || x is UITextView { return false }
            v = x.superview
        }
        return true
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

@MainActor
enum HiddenLock {
    /// One recognizer on every window the app has (idempotent; the model's `hiddenLock` is what it calls).
    static func install(_ action: @escaping () -> Void) {
        for scene in UIApplication.shared.connectedScenes {
            for w in (scene as? UIWindowScene)?.windows ?? [] where !(w.gestureRecognizers ?? []).contains(where: { $0 is HiddenLockRecognizer }) {
                w.addGestureRecognizer(HiddenLockRecognizer(onLock: action))
            }
        }
    }
}

/// The code screen lives in a window of its own, above every other window the app has, so nothing presented from the app
/// (a sheet, a menu such as the account switcher's, an alert, a keyboard) can show over it or be touched behind it. The
/// window is made when the app closes behind the code and taken away when the right code is typed.
@MainActor
final class EntryGateWindow {
    static let shared = EntryGateWindow()
    private var window: UIWindow?
    var isShown: Bool { window != nil }

    func show(model: AppModel) {
        guard window == nil,
              let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first(where: { $0.activationState != .unattached })
        else { return }
        // whatever was being typed stops
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        let w = UIWindow(windowScene: scene)
        w.windowLevel = UIWindow.Level.alert + 100
        let host = UIHostingController(rootView: EntryGateRoot().environment(model))
        host.view.backgroundColor = .clear
        host.view.accessibilityViewIsModal = true
        w.rootViewController = host
        w.makeKeyAndVisible()
        window = w
    }

    func hide() {
        guard let w = window else { return }
        w.isHidden = true
        window = nil
        // the app's own window is the key window again
        if let scene = w.windowScene, let main = scene.windows.first(where: { !$0.isHidden }) { main.makeKey() }
    }
}

/// What the gate window hosts: the code screen in the app's tint and appearance.
struct EntryGateRoot: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        EntryGateView()
            .tint(Theme.tint)
            .preferredColorScheme(model.appearance.colorScheme)
    }
}
