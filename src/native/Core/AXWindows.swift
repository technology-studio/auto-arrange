import ApplicationServices
import Cocoa
import Foundation

/// Get a map from CGWindowID -> AX screen position/size for all accessible windows.
/// AX is space-filtered: returns only windows on the current desktop (and
/// all-spaces windows). Call after a real Ctrl+N switch to scope to a desktop.
func getAXWindowPositions() -> [Int: (position: [Int], size: [Int], title: String)] {
    var result: [Int: (position: [Int], size: [Int], title: String)] = [:]
    let runningApps = NSWorkspace.shared.runningApplications
    for app in runningApps {
        guard app.activationPolicy == .regular else { continue }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        var windowsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &windowsRef) == .success,
              let windows = windowsRef as? [AXUIElement] else { continue }

        for win in windows {
            var wid: CGWindowID = 0
            guard _AXUIElementGetWindow(win, &wid) == .success else { continue }

            var posRef: CFTypeRef?
            var sizeRef: CFTypeRef?
            var titleRef: CFTypeRef?
            AXUIElementCopyAttributeValue(win, kAXPositionAttribute as CFString, &posRef)
            AXUIElementCopyAttributeValue(win, kAXSizeAttribute as CFString, &sizeRef)
            AXUIElementCopyAttributeValue(win, kAXTitleAttribute as CFString, &titleRef)

            var point = CGPoint.zero
            var size = CGSize.zero
            if let pv = posRef { AXValueGetValue(pv as! AXValue, .cgPoint, &point) }
            if let sv = sizeRef { AXValueGetValue(sv as! AXValue, .cgSize, &size) }
            let title = (titleRef as? String) ?? ""

            result[Int(wid)] = (
                position: [Int(point.x), Int(point.y)],
                size: [Int(size.width), Int(size.height)],
                title: title
            )
        }
    }
    return result
}

/// Detect whether a popup/context menu is currently open. Uses the CG
/// window list — popup menus render as elevated-layer windows owned by
/// the host app (verified empirically: Chrome's right-click context menu
/// appears as `layer=101 Google Chrome [151x130]`). AX-based detection
/// is unreliable: context menus don't appear in AX trees and don't change
/// the focused element. If `pid` is given, only flag menus owned by that
/// app — avoids false positives from persistent layer>0 floats (Wispr
/// Flow, status menubar icons, Window Server's menu bar, the Dock).
/// Persistent always-on layer>0 overlays that show up in every CG dump
/// regardless of whether a context menu is open. Add to this list as new
/// noise sources are observed.
private let persistentOverlayOwners: Set<String> = [
    "Window Server", "Dock", "Wispr Flow", "Control Centre", "TextInputMenuAgent",
    "Spotlight", "PostgresMenuHelper", "Ollama", "Meeter", "Okta Verify",
    "Jamf Connect", "Support", "1Password", "Google Drive", "Zscaler"
]

func isContextMenuVisible(pid: pid_t? = nil) -> (visible: Bool, owner: String) {
    let cgList = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    for w in cgList {
        let layer = w["kCGWindowLayer"] as? Int ?? 0
        guard layer > 0 else { continue }
        let ownerPid = w["kCGWindowOwnerPID"] as? pid_t ?? 0
        if let pid = pid, ownerPid != pid { continue }
        guard let owner = w["kCGWindowOwnerName"] as? String else { continue }
        if persistentOverlayOwners.contains(owner) { continue }
        let bounds = w["kCGWindowBounds"] as? [String: Any] ?? [:]
        let h = bounds["Height"] as? Double ?? 0
        if h < 60 { continue }
        return (true, owner)
    }
    return (false, "")
}

/// Locate the AX element for a given CG wid by iterating regular running
/// apps. Returns nil if the window isn't AX-accessible from the current
/// desktop (AX is space-filtered).
func findAXWindow(forWid wid: Int) -> AXUIElement? {
    for app in NSWorkspace.shared.runningApplications.filter({ $0.activationPolicy == .regular }) {
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &ref) == .success,
              let wins = ref as? [AXUIElement] else { continue }
        for win in wins {
            var curWid: CGWindowID = 0
            if _AXUIElementGetWindow(win, &curWid) == .success && Int(curWid) == wid {
                return win
            }
        }
    }
    return nil
}

/// Convenience wrapper: find AX element for `wid` and set position+size.
func axSetWindowGeometryByWid(wid: Int, position: [Int], size: [Int]) -> Bool {
    guard let win = findAXWindow(forWid: wid) else { return false }
    return setAXWindowGeometry(win, position: position, size: size)
}

/// Move a window's top-left to a point via AX. Used to stash siblings or
/// place a target at a unique slot before the title-bar grab.
func axSetWindowPosition(wid: Int, to point: CGPoint) {
    guard let win = findAXWindow(forWid: wid) else { return }
    var p = point
    if let v = AXValueCreate(.cgPoint, &p) {
        AXUIElementSetAttributeValue(win, kAXPositionAttribute as CFString, v)
    }
}

/// Sets a window's position and size via AX. Order matters: position first
/// (so macOS doesn't clamp size to current screen), then size, then position
/// again (size change can shift the window). Verifies within ±5px tolerance.
///
/// Cross-display moves: when the target position is on a different
/// monitor than the window's current position, the first setPosition
/// teleports the window across but the window manager settles the move
/// asynchronously. Setting size before that settles → macOS clamps to
/// the source display's bounds (e.g., a saved DELL-sized [2056, 1200]
/// becomes laptop-clamped [1440-ish, …]). We poll AX position until the
/// window lands on the target screen (or 500 ms timeout) before sizing.
func setAXWindowGeometry(_ window: AXUIElement, position: [Int], size: [Int]) -> Bool {
    var pos = CGPoint(x: CGFloat(position[0]), y: CGFloat(position[1]))
    var sz = CGSize(width: CGFloat(size[0]), height: CGFloat(size[1]))

    let currentPos = readAXPoint(window, kAXPositionAttribute) ?? .zero
    let targetScreen = nsScreenContainingAXPoint(pos)
    let currentScreen = nsScreenContainingAXPoint(currentPos)
    let crossDisplay = targetScreen != nil && targetScreen?.frame != currentScreen?.frame

    if let posValue = AXValueCreate(.cgPoint, &pos) {
        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, posValue)
    }
    if crossDisplay, let target = targetScreen {
        waitForWindowOnScreen(window: window, screen: target, timeout: 0.5)
    }
    if let sizeValue = AXValueCreate(.cgSize, &sz) {
        AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, sizeValue)
    }
    if crossDisplay { Thread.sleep(forTimeInterval: 0.05) }
    if let posValue = AXValueCreate(.cgPoint, &pos) {
        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, posValue)
    }
    if crossDisplay { Thread.sleep(forTimeInterval: 0.05) }

    let checkPoint = readAXPoint(window, kAXPositionAttribute) ?? .zero
    let checkSize = readAXSize(window, kAXSizeAttribute) ?? .zero

    let posOk = abs(checkPoint.x - CGFloat(position[0])) < 5 && abs(checkPoint.y - CGFloat(position[1])) < 5
    let sizeOk = abs(checkSize.width - CGFloat(size[0])) < 5 && abs(checkSize.height - CGFloat(size[1])) < 5
    return posOk && sizeOk
}

private func readAXPoint(_ window: AXUIElement, _ attr: String) -> CGPoint? {
    var ref: CFTypeRef?
    guard AXUIElementCopyAttributeValue(window, attr as CFString, &ref) == .success,
          let v = ref else { return nil }
    var p = CGPoint.zero
    AXValueGetValue(v as! AXValue, .cgPoint, &p)
    return p
}

private func readAXSize(_ window: AXUIElement, _ attr: String) -> CGSize? {
    var ref: CFTypeRef?
    guard AXUIElementCopyAttributeValue(window, attr as CFString, &ref) == .success,
          let v = ref else { return nil }
    var s = CGSize.zero
    AXValueGetValue(v as! AXValue, .cgSize, &s)
    return s
}

/// Poll AX position until the window's top-left lands on `screen`, or
/// timeout. Used before setSize on a cross-display move to ensure macOS
/// won't clamp the size to the source display's bounds.
private func waitForWindowOnScreen(window: AXUIElement, screen: NSScreen, timeout: TimeInterval) {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if let p = readAXPoint(window, kAXPositionAttribute),
           NSPointInRect(nsPointFromAXPoint(p), screen.frame) {
            return
        }
        Thread.sleep(forTimeInterval: 0.03)
    }
}
