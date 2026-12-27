import SwiftUI

/// The suite's dark skin: a near-black ground, raised cards, one accent (from the xcconfig).
enum Theme {
    static let background = Color(red: 0.043, green: 0.043, blue: 0.047)
    static let card = Color(red: 0.09, green: 0.094, blue: 0.106)
    static let cardRaised = Color(red: 0.13, green: 0.137, blue: 0.153)
    static let secondaryText = Color(white: 0.62)
    static let danger = Color(red: 0.86, green: 0.36, blue: 0.33)
    static let accent = Color(hex: AppConfig.accentHex) ?? Color(red: 0.29, green: 0.365, blue: 0.43)
    /// The accent lifted for text and icons on the dark ground (the stock slate is too dark to read as a tint).
    static let tint = accent.blend(.white, 0.45)
}

extension Color {
    init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(red: Double((v >> 16) & 0xff) / 255, green: Double((v >> 8) & 0xff) / 255, blue: Double(v & 0xff) / 255)
    }

    func blend(_ other: Color, _ t: Double) -> Color {
        let a = UIColor(self), b = UIColor(other)
        var (r1, g1, b1, a1): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        var (r2, g2, b2, a2): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        a.getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        b.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        return Color(red: r1 + (r2 - r1) * t, green: g1 + (g2 - g1) * t, blue: b1 + (b2 - b1) * t)
    }
}

struct CardStyle: ViewModifier {
    func body(content: Content) -> some View {
        content.padding(16).background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

extension View {
    func card() -> some View { modifier(CardStyle()) }

    /// The skin on a list: the dark ground behind the rows, cards for the rows.
    func hearthList() -> some View {
        self.scrollContentBackground(.hidden).background(Theme.background)
    }
}

/// "Updated 3 min ago" over a list shown from the device's copy.
struct CacheAgeLine: View {
    let updated: Date?
    var offline: Bool = false
    var body: some View {
        if let updated {
            TimelineView(.periodic(from: .now, by: 30)) { _ in
                Text(offline ? "Offline -- updated \(updated, format: .relative(presentation: .named))" : "Updated \(updated, format: .relative(presentation: .named))")
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText)
                    .accessibilityIdentifier("cacheAgeLine")
            }
        }
    }
}

/// The API's sentence, as it said it.
struct ErrorLine: View {
    let message: String
    var body: some View {
        Label(message, systemImage: "exclamationmark.triangle")
            .font(.callout)
            .foregroundStyle(Theme.danger)
            .accessibilityIdentifier("errorLine")
    }
}

struct EmptyState: View {
    let systemImage: String
    let text: LocalizedStringKey
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: systemImage).font(.system(size: 44)).foregroundStyle(Theme.secondaryText)
            Text(text).font(.title3).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 60)
    }
}

/// A row's chrome inside a skinned list.
extension View {
    func hearthRow() -> some View { self.listRowBackground(Theme.card).listRowSeparatorTint(Color.white.opacity(0.08)) }
}
