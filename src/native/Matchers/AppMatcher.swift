import Foundation

/// Per-app strategy for fingerprinting and matching windows. Each app that
/// needs window-identity beyond title (e.g. Chrome's URL fingerprints) provides
/// an implementation. Core save/restore logic stays app-agnostic.
protocol AppMatcher {
    /// Must match `kCGWindowOwnerName` for this app's windows.
    var appName: String { get }

    /// Compute fingerprints for all currently running windows of this app.
    /// Returns: AS-window-id → fingerprint string.
    /// The fingerprint is opaque to the core; the matcher decides format.
    /// Empty if app isn't running, automation denied, or no fingerprintable
    /// windows.
    func computeFingerprints() -> [Int: String]

    /// Front-most window's AS-id (after a real Ctrl+N switch). Used by save's
    /// mapping pass to identify which AS window lives on the now-active desktop.
    /// Returns 0 if app has no windows or isn't reachable.
    func frontWindowASId() -> Int

    /// At restore time, returns AS-id → CG-wid for current windows. Used to
    /// resolve a saved fingerprint to a current CG window.
    func widByASId() -> [Int: Int]

    /// Strip app-specific decoration from an AX title so it can be compared
    /// against an AS-side title. (E.g. Chrome's AX titles have a
    /// " - Google Chrome" suffix that AS titles don't.)
    func normalizeAXTitle(_ s: String) -> String
}

enum AppMatcherRegistry {
    static let matchers: [String: AppMatcher] = [
        ChromeMatcher().appName: ChromeMatcher(),
    ]

    static func matcher(for appName: String) -> AppMatcher? {
        return matchers[appName]
    }
}
