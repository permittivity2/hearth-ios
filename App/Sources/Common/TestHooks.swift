import Foundation

/// The launch arguments the UI tests drive the app with (`-HearthResetState`, `-HearthDemo...`, `-HearthLock ...`):
/// read in Debug builds only. A Release build sees none, so no launcher can wipe state, swap the realm for a made-up
/// one or switch the lock off in it (review 4, finding 12). The UI tests and the phone builds are Debug.
enum TestHooks {
    #if DEBUG
    static let arguments: [String] = ProcessInfo.processInfo.arguments
    #else
    static let arguments: [String] = []
    #endif
}
