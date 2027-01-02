import SwiftUI

/// Covers chat while the app is not in front (the app switcher's picture, a call's banner) and while the screen is
/// recorded or mirrored (`UIScreen.isCaptured`). A screenshot cannot be stopped on iOS: it is taken before an app hears.
struct ChatShield: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase
    @State private var captured = UIScreen.main.isCaptured
    func body(content: Content) -> some View {
        content
            .overlay {
                if scenePhase != .active || captured {
                    ZStack {
                        Rectangle().fill(.ultraThickMaterial)
                        VStack(spacing: 10) {
                            Image(systemName: "eye.slash").font(.system(size: 36))
                            Text(captured ? "Chat is hidden while the screen is recorded or shared." : "Chat is hidden while the app is in the background.")
                                .font(.callout).multilineTextAlignment(.center).padding(.horizontal, 30)
                        }
                        .foregroundStyle(Theme.secondaryText)
                    }
                    .ignoresSafeArea()
                    .accessibilityIdentifier("chatShield")
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIScreen.capturedDidChangeNotification)) { _ in
                captured = UIScreen.main.isCaptured
            }
    }
}

extension View {
    func chatShield() -> some View { modifier(ChatShield()) }
}
