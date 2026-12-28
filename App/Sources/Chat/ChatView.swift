import SwiftUI

/// A place kept for chat. A repository would implement this protocol against the suite's chat abilities when they
/// exist.
protocol ChatRepository: Sendable {
    func rooms() async throws -> [String]
}

/// The Chat tab: a page with one line until chat is built.
struct ChatView: View {
    @Environment(AppModel.self) private var model
    static let comingWords = "Coming end of Q1 2027 or before"

    var body: some View {
        MoreAwareStack {
            VStack {
                Spacer()
                Text(Self.comingWords)
                    .font(.title3)
                    .foregroundStyle(Theme.secondaryText)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                    .accessibilityIdentifier("chatComing")
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.background)
            .navigationTitle("Chat")
            .titleWithInvites(String(localized: "Chat"), enabled: model.active?.invites != nil)
        }
    }
}
