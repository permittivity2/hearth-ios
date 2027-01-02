import SwiftUI
import UserNotifications
import HearthAPI
import HearthCache

@main
struct HearthApp: App {
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .tint(Theme.tint)
                .preferredColorScheme(model.appearance.colorScheme)
                .task { await model.start() }
                .onOpenURL { model.handle(url: $0) }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                model.entry.wentToBackground()
                model.wentToBackground()
                model.scheduleBackgroundCheck()
            case .active:
                model.entry.cameBack()
                Task { await model.cameToForeground() }
            default: break
            }
        }
        .backgroundTask(.appRefresh(AppConfig.mailCheckTask)) {
            await model.checkMail(notify: true)
            await model.checkChatLocked()
            await model.flushOutbox()
            await model.scheduleBackgroundCheck()
        }
    }
}

extension Appearance {
    /// nil: as the system is.
    var colorScheme: ColorScheme? {
        switch self { case .system: nil; case .light: .light; case .dark: .dark }
    }
    var label: LocalizedStringKey {
        switch self { case .system: "System"; case .light: "Light"; case .dark: "Dark" }
    }
}

/// Shows a notification while the app is open too.
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        ChatNotifier.register()
        return true
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
    /// A tap on a new-mail notification: its account on screen, its message open (`AppModel.open`).
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        if info["kind"] as? String == "chat", let account = info["account"] as? String {
            await MainActor.run { NotificationRouter.shared.chat = account }
            return
        }
        guard let route = MailNotificationRoute(userInfo: response.notification.request.content.userInfo) else { return }
        await MainActor.run { NotificationRouter.shared.pending = route }
    }
}

/// Holds a notification's tap until the accounts are read (a tap can start the app).
@MainActor
@Observable
final class NotificationRouter {
    static let shared = NotificationRouter()
    var pending: MailNotificationRoute?
    /// A chat notification's tap: that account's Chat tab.
    var chat: String?
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    private var router = NotificationRouter.shared

    var body: some View {
        content
            .onAppear { HiddenLock.install { model.hiddenLock() } }
            // the code screen: a window of its own above everything (`EntryGateWindow`)
            .onChange(of: model.entry.locked && model.phase == .signedIn, initial: true) { _, show in
                if show { EntryGateWindow.shared.show(model: model) } else { EntryGateWindow.shared.hide() }
            }
            .onChange(of: scenePhase) { _, p in
                guard p == .active else { return }
                HiddenLock.install { model.hiddenLock() }
                if model.entry.locked && model.phase == .signedIn { EntryGateWindow.shared.show(model: model) }
            }
            .onChange(of: router.pending, initial: true) { _, _ in route() }
            .onChange(of: router.chat, initial: true) { _, _ in route() }
            .onChange(of: model.phase) { _, _ in route() }
    }

    private func route() {
        if model.phase == .signedIn, let a = router.chat {
            router.chat = nil
            model.switchTo(a)
            model.choose(tab: "chat")
        }
        guard model.phase == .signedIn, let r = router.pending else { return }
        router.pending = nil
        model.open(r)
    }

    private var content: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            switch model.phase {
            case .starting:
                ProgressView()
            case .signedOut:
                OnboardingView()
            case .signedIn:
                MainView()
                    .id(model.active?.id ?? "")
                    // closed behind the Entry Code: nothing of the app is reachable, for a finger or for VoiceOver
                    .allowsHitTesting(!model.entry.locked)
                    .accessibilityHidden(model.entry.locked)
                    // and not drawn, so not even one frame of it shows before the code screen's window is up
                    .opacity(model.entry.locked ? 0 : 1)
                    .overlay {
                        if model.showEntryOffer { EntryOfferView().transition(.opacity) }
                    }
            }
            // the app switcher's picture (and a screen recording's frame) shows nothing while a code is set
            if model.entry.hasCode && model.phase == .signedIn && scenePhase != .active { EntryShield() }
        }
    }
}
