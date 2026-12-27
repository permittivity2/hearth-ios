import SwiftUI

struct LockView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "lock.fill").font(.system(size: 54)).foregroundStyle(Theme.tint)
            Text("\(AppConfig.appName) is locked").font(.title2.bold())
            if let f = model.lock.failure { ErrorLine(message: f) }
            Button("Unlock with \(model.lock.biometryName)") { Task { await model.lock.unlock() } }
                .buttonStyle(.borderedProminent).tint(Theme.accent)
                .accessibilityIdentifier("unlockButton")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background)
        .task { await model.lock.unlock() }
    }
}
