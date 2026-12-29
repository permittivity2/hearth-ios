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
    ],
    targets: [
        .target(name: "HearthAPI"),
        .target(name: "HearthAuth", dependencies: ["HearthAPI"]),
        .target(name: "HearthCache", dependencies: ["HearthAPI"]),
        .testTarget(name: "HearthKitTests", dependencies: ["HearthAPI", "HearthAuth", "HearthCache"], resources: [.copy("Fixtures")]),
    ]
)
