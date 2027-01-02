// swift-tools-version: 6.0
import PackageDescription

// The app's core, without UI: the API client, the sign-in, the on-device copy. The screens live in the app target.
let package = Package(
    name: "HearthKit",
    defaultLocalization: "en",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "HearthAPI", targets: ["HearthAPI"]),
        .library(name: "HearthAuth", targets: ["HearthAuth"]),
        .library(name: "HearthCache", targets: ["HearthCache"]),
        .library(name: "HearthChatKit", targets: ["HearthChatKit"]),
        .library(name: "HearthEntry", targets: ["HearthEntry"]),
    ],
    targets: [
        .target(name: "HearthAPI"),
        .target(name: "HearthAuth", dependencies: ["HearthAPI"]),
        .target(name: "HearthCache", dependencies: ["HearthAPI"]),
        // chat's logic in plain Swift (the relay calls, the live connection's rules, the sync loop, the passcode
        // screens' state): no crypto here -- that is the core's (`HearthChat`, linked by the app only), so these
        // tests run anywhere
        .target(name: "HearthChatKit", dependencies: ["HearthAPI"]),
        // the Entry Code's rules (phones only; a gate, not encryption): plain Swift with CommonCrypto's PBKDF2
        .target(name: "HearthEntry"),
        .testTarget(name: "HearthKitTests", dependencies: ["HearthAPI", "HearthAuth", "HearthCache", "HearthChatKit", "HearthEntry"], resources: [.copy("Fixtures")]),
    ]
)
