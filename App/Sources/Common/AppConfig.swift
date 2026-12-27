import SwiftUI

/// What `Config/Hearth.xcconfig` set, read back from Info.plist: the only place a brand or a suite is named.
enum AppConfig {
    private static func value(_ key: String) -> String {
        (Bundle.main.object(forInfoDictionaryKey: key) as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
    }
    static var appName: String { value("CFBundleDisplayName").isEmpty ? "Hearth" : value("CFBundleDisplayName") }
    static var bundleId: String { Bundle.main.bundleIdentifier ?? "app.hearth" }
    static var defaultBaseDomain: String { value("HearthDefaultBaseDomain") }
    static var sourceURL: URL? { URL(string: value("HearthSourceURL")) }
    static var version: String { value("CFBundleShortVersionString") }
    static var build: String { value("CFBundleVersion") }
    static var accentHex: String { value("HearthAccent") }
    static var redirectURI: String { "\(bundleId.lowercased()):/oauth2redirect" }
    static var mailCheckTask: String { "\(bundleId).mailcheck" }
}
