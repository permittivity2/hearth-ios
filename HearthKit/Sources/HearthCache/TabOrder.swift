import Foundation

/// The order of the tabs, per account on this device (Settings, Tab order). The bar shows the first ones; an iPhone's
/// More lists the rest, an iPad's More the rest past the fourth. Mail stays the tab the app opens on.
public enum TabOrder {
    /// Gardner's default (2026-12-28): Search, Mail, Chat, Calendar, Drive, Contacts, Notes; Settings last.
    public static let standard = ["search", "mail", "chat", "calendar", "drive", "contacts", "notes", "settings"]

    public static func key(_ account: String) -> String { "tabOrder:\(account)" }

    /// The saved order made whole: tabs the suite does not offer left out, each once; a tab the saved order lacks (new
    /// in this version, or offered since) goes at the end, before Settings. No saved order: the standard one.
    public static func arrange(saved: [String]?, available: [String]) -> [String] {
        let avail = Set(available)
        var seen = Set<String>()
        guard let saved, !saved.isEmpty else {
            return standard.filter { avail.contains($0) } + available.filter { !standard.contains($0) && seen.insert($0).inserted }
        }
        var out = saved.filter { avail.contains($0) && seen.insert($0).inserted }
        let missing = (standard + available).filter { avail.contains($0) && !out.contains($0) && $0 != "settings" }
        var added = Set<String>()
        let extra = missing.filter { added.insert($0).inserted }
        if let s = out.firstIndex(of: "settings") { out.insert(contentsOf: extra, at: s) } else { out += extra }
        if avail.contains("settings") && !out.contains("settings") { out.append("settings") }
        return out
    }

    public static func load(account: String, available: [String], defaults: UserDefaults = .standard) -> [String] {
        arrange(saved: defaults.stringArray(forKey: key(account)), available: available)
    }

    public static func save(_ order: [String], account: String, defaults: UserDefaults = .standard) {
        defaults.set(order, forKey: key(account))
    }

    public static func reset(account: String, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key(account))
    }

    /// Moves the tab at `from` one place left (-1) or right (+1); the order as it was when it cannot move.
    public static func move(_ order: [String], _ tab: String, by step: Int) -> [String] {
        guard let i = order.firstIndex(of: tab) else { return order }
        let j = i + step
        guard order.indices.contains(j) else { return order }
        var o = order
        o.swapAt(i, j)
        return o
    }
}
