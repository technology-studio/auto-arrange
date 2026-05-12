import Foundation

func getSpacesInfo() -> (displayId: String, currentSpaceId: Int, allSpaceIds: [Int]) {
    let conn = CGSMainConnectionID()
    let spacesInfo = CGSCopyManagedDisplaySpaces(conn) as! [[String: Any]]
    guard let display = spacesInfo.first else {
        return ("Main", 0, [])
    }
    let displayId = display["Display Identifier"] as? String ?? "Main"
    let current = display["Current Space"] as? [String: Any] ?? [:]
    let currentId = current["ManagedSpaceID"] as? Int ?? 0
    let spaces = (display["Spaces"] as? [[String: Any]] ?? []).compactMap { $0["ManagedSpaceID"] as? Int }
    return (displayId, currentId, spaces)
}

func getWindowSpace(_ wid: Int) -> (spaceIds: [Int], isAllSpaces: Bool) {
    let conn = CGSMainConnectionID()
    let spaces = CGSCopySpacesForWindows(conn, 0x7, [wid] as CFArray) as? [Int] ?? []
    return (spaces, spaces.count > 1)
}

/// macOS key codes for digit keys 1..9 (used by "Switch to Desktop N" shortcut).
let digitKeyCodes: [Int] = [18, 19, 20, 21, 23, 22, 26, 28, 25]

/// Real desktop switch via Ctrl+<N>. Triggers actual macOS space transition
/// (unlike CGSManagedDisplaySetCurrentSpace which leaves the compositor desynced).
/// Requires the user to have enabled "Switch to Desktop N" shortcuts.
func realSwitchToDesktop(_ desktopIndex: Int) {
    guard desktopIndex >= 1 && desktopIndex <= digitKeyCodes.count else { return }
    let code = digitKeyCodes[desktopIndex - 1]
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    p.arguments = ["-e", "tell application \"System Events\" to key code \(code) using control down"]
    try? p.run()
    p.waitUntilExit()
    Thread.sleep(forTimeInterval: 0.4)  // baseline 0.6; restore-loop reliant — keep some margin
}

/// Fix compositor desync after CGSManagedDisplaySetCurrentSpace by triggering
/// a real space switch via System Events (goes through the Dock/WindowManager).
func fixCompositor() {
    log("[fix] Compositor fix: sending Ctrl+Right...")
    let right = Process()
    right.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    right.arguments = ["-e", "tell application \"System Events\" to key code 124 using control down"]
    try! right.run()
    right.waitUntilExit()
    Thread.sleep(forTimeInterval: 0.7)

    log("[fix] Compositor fix: sending Ctrl+Left...")
    let left = Process()
    left.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    left.arguments = ["-e", "tell application \"System Events\" to key code 123 using control down"]
    try! left.run()
    left.waitUntilExit()
    Thread.sleep(forTimeInterval: 0.7)
    log("[fix] Compositor fix done.")
}
