import ApplicationServices
import Foundation

/// Per-app strategy for fingerprinting and matching windows. Each app that
/// needs window-identity beyond title (e.g. Chrome's URL fingerprints) provides
/// an implementation. Core save/restore logic stays app-agnostic.
protocol AppMatcher {
    /// Must match `kCGWindowOwnerName` for this app's windows.
    var appName: String { get }

    /// Compute fingerprint candidates for all currently running windows of
    /// this app. Returns: AS-window-id → ordered candidates (most stable
    /// first). Candidates are opaque to the core; the matcher decides format,
    /// but each candidate must be unique to its window at computation time.
    /// Empty if app isn't running, automation denied, or no fingerprintable
    /// windows.
    func computeFingerprints() -> [Int: [String]]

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

/// For each given CG window of this matcher's app, AX-raise it and ask
/// `frontWindowASId()` — the window just raised becomes front, so its AS-id
/// resolves to its fingerprint candidates. This pairs every window's wid to
/// its candidates, not just the natural front (which only resolves one window
/// per desktop). Used by both save and restore.
/// Windows whose space isn't the current one are skipped — AX exposes
/// fullscreen windows from other spaces, and raising one would switch to it.
func resolveFingerprintsByRaising(
    matcher: AppMatcher,
    wids: [Int],
    fingerprints: [Int: [String]]
) -> [Int: [String]] {
    var out: [Int: [String]] = [:]
    let (_, currentSpaceId, _) = getSpacesInfo()
    for wid in wids {
        let (spaceIds, isAllSpaces) = getWindowSpace(wid)
        if !isAllSpaces && !spaceIds.contains(currentSpaceId) {
            log("[fingerprint] skip wid=\(wid): not on current space \(currentSpaceId)")
            continue
        }
        guard let ax = findAXWindow(forWid: wid) else { continue }
        AXUIElementPerformAction(ax, kAXRaiseAction as CFString)
        Thread.sleep(forTimeInterval: 0.12)
        let frontId = matcher.frontWindowASId()
        guard frontId > 0, let fps = fingerprints[frontId], !fps.isEmpty else { continue }
        out[wid] = fps
    }
    return out
}
