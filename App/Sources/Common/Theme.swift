import SwiftUI

/// The suite's skin in two shades: a near-black ground with raised cards (dark), or a pale ground with white cards
/// (light); one accent (from the xcconfig). Which one shows is the person's choice in Settings (`Appearance`: as the
/// system is, by default); every colour here follows it.
enum Theme {
    static let background = dynamic(dark: Color(red: 0.043, green: 0.043, blue: 0.047), light: Color(red: 0.949, green: 0.949, blue: 0.965))
    static let card = dynamic(dark: Color(red: 0.09, green: 0.094, blue: 0.106), light: .white)
    static let cardRaised = dynamic(dark: Color(red: 0.13, green: 0.137, blue: 0.153), light: Color(red: 0.91, green: 0.91, blue: 0.93))
    static let secondaryText = dynamic(dark: Color(white: 0.62), light: Color(white: 0.38))
    static let danger = dynamic(dark: Color(red: 0.86, green: 0.36, blue: 0.33), light: Color(red: 0.75, green: 0.2, blue: 0.17))
    static let separator = dynamic(dark: Color.white.opacity(0.08), light: Color.black.opacity(0.1))
    static let accent = Color(hex: AppConfig.accentHex) ?? Color(red: 0.29, green: 0.365, blue: 0.43)
    /// The accent for text and icons: lifted on the dark ground (the stock slate is too dark to read there), a
    /// little deeper on the light one.
    static let tint = dynamic(dark: accent.blend(.white, 0.45), light: accent.blend(.black, 0.1))
    /// The unread dot: the tint, a touch brighter so it reads at 10 points.
    static let unread = dynamic(dark: accent.blend(.white, 0.55), light: accent.blend(.black, 0.05))

    static func dynamic(dark: Color, light: Color) -> Color {
        let d = UIColor(dark), l = UIColor(light)
        return Color(UIColor { $0.userInterfaceStyle == .dark ? d : l })
    }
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

    /// The skin on a list: the ground behind the rows, cards for the rows.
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
    func hearthRow() -> some View { self.listRowBackground(Theme.card).listRowSeparatorTint(Theme.separator) }
}

/// iOS's share sheet for what the app fetched first (a drive link, a downloaded file).
struct Shareable: Identifiable {
    let id = UUID()
    let items: [Any]
}

struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
