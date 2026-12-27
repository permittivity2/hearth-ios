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
                model.lock.wentToBackground()
                model.scheduleBackgroundCheck()
            case .active:
                model.lock.cameBack()
                Task { await model.cameToForeground() }
            default: break
            }
        }
        .backgroundTask(.appRefresh(AppConfig.mailCheckTask)) {
            await model.checkMail(notify: true)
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
        return true
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            switch model.phase {
            case .starting:
                ProgressView()
            case .signedOut:
                OnboardingView()
            case .signedIn:
                MainView()
                    .overlay {
                        if model.lock.locked { LockView().transition(.opacity) }
                    }
            }
        }
    }
}
