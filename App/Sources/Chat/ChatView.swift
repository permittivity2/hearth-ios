import SwiftUI

/// A place kept for chat: the tab shows only when the suite's index lists a `chat` family. A repository would
/// implement this protocol against the suite's chat abilities when they exist.
protocol ChatRepository: Sendable {
    func rooms() async throws -> [String]
}

struct ChatView: View {
    var body: some View {
        NavigationStack {
            EmptyState(systemImage: "bubble.left.and.bubble.right", text: "Chat is coming. This suite lists it; this version of the app does not speak it yet.")
                .navigationTitle("Chat")
                .background(Theme.background)
        }
    }
}
