import ApplicationServices
import Cocoa
import CoreGraphics
import Foundation

/// Title-bar mouse-down + 1-px drag + Ctrl+<N>. Assumes the caller has
/// already placed `axWindow` on the current (source) desktop, activated
/// the owning app, and raised the AX element. Caller is responsible for
/// any pre/post desktop switches.
///
/// Parameters from the Hammerspoon issue #3698 Sequoia workaround:
/// click at title-bar center-X, y+4; single 1-px drag; ~150 ms hold
/// before the keystroke and ~500 ms after, before mouseUp.
func dragHeldWindowToDesktop(wid: Int, targetDesktopIndex: Int, axWindow: AXUIElement) -> Bool {
    var targetPid: pid_t = 0
    AXUIElementGetPid(axWindow, &targetPid)
    var posRef: CFTypeRef?
    var sizeRef: CFTypeRef?
    AXUIElementCopyAttributeValue(axWindow, kAXPositionAttribute as CFString, &posRef)
    AXUIElementCopyAttributeValue(axWindow, kAXSizeAttribute as CFString, &sizeRef)
    var pos = CGPoint.zero
    var size = CGSize.zero
    if let p = posRef { AXValueGetValue(p as! AXValue, .cgPoint, &pos) }
    if let s = sizeRef { AXValueGetValue(s as! AXValue, .cgSize, &size) }

    // y+2 lands in the OS-reserved title-bar drag strip above any app's
    // content or tab bar. Chrome stacks tabs at y+4..y+30 — clicking
    // there grabs a tab, not the window.
    // Click target: x+80, y+12. Avoids three traps:
    //   - top-edge resize handle (y ≤ ~5)
    //   - traffic-light buttons (x ≤ ~70)
    //   - Chrome's tab strip (x > ~80, y > ~4 hits a tab)
    // The 70..90px column at y=8..20 is the drag-handle gap between the
    // window controls and the first tab — present in Chrome and harmless
    // for native apps (still in title bar).
    //
    // SLOW=<seconds> env var: when set to a positive number, pause that
    // many seconds at each drag step (mouse-down, post-drag, post-keystroke)
    // for visual debugging. Unset / 0 / non-numeric → normal speed.
    let slowSec = Double(ProcessInfo.processInfo.environment["SLOW"] ?? "") ?? 0
    let slow = slowSec > 0

    let click = CGPoint(x: pos.x + 80, y: pos.y + 12)
    let src = CGEventSource(stateID: .hidSystemState)
    log("[move ] wid=\(wid) → desktop #\(targetDesktopIndex); click at [\(Int(click.x)),\(Int(click.y))]\(slow ? " (SLOW: \(slowSec)s/step)" : "")")

    trace("pre-mouse-down", wid: wid, pid: targetPid)
    // Force-release Ctrl: after a previous dispatch's Ctrl+<N>, the
    // modifier can stay registered with the next mouse-down, making
    // Chrome interpret it as Ctrl+click → context menu (verified via
    // post-mouse-down probe firing within 30 ms of the click).
    let clearCtrl = CGEvent(keyboardEventSource: src, virtualKey: 0x3B, keyDown: false)
    clearCtrl?.flags = CGEventFlags(rawValue: 0)
    clearCtrl?.post(tap: .cghidEventTap)
    Thread.sleep(forTimeInterval: 0)       // baseline 0.05; bench OK at 0

    CGWarpMouseCursorPosition(click)
    Thread.sleep(forTimeInterval: 0.02)
    trace("post-warp", pid: targetPid)
    let down = CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: click, mouseButton: .left)!
    down.post(tap: .cghidEventTap)
    if slow { log("[move ] (SLOW) mouse-down done — pause \(slowSec)s"); Thread.sleep(forTimeInterval: slowSec) } else { Thread.sleep(forTimeInterval: 0.03) }
    trace("post-mouse-down", wid: wid, pid: targetPid)

    let dragPoint = CGPoint(x: click.x + 1, y: click.y)
    CGWarpMouseCursorPosition(dragPoint)
    let drag = CGEvent(mouseEventSource: src, mouseType: .leftMouseDragged, mouseCursorPosition: dragPoint, mouseButton: .left)!
    drag.post(tap: .cghidEventTap)
    if slow { log("[move ] (SLOW) 1-px drag done — pause \(slowSec)s"); Thread.sleep(forTimeInterval: slowSec) } else { Thread.sleep(forTimeInterval: 0.15) }
    trace("post-drag", wid: wid, pid: targetPid)

    let numberKeyCodes: [CGKeyCode] = [0x12, 0x13, 0x14, 0x15, 0x17, 0x16, 0x1A, 0x1C, 0x19]
    let keyCode = numberKeyCodes[targetDesktopIndex - 1]
    log("[move ] sending Ctrl+\(targetDesktopIndex)...")
    let keyDown = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: true)
    keyDown?.flags = .maskControl
    keyDown?.post(tap: .cghidEventTap)
    let keyUp = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: false)
    keyUp?.flags = .maskControl
    keyUp?.post(tap: .cghidEventTap)
    // Pinned: community Sequoia workaround needs 400-600 ms here for the
    // window-carry transition to complete. Don't push below 400 without
    // re-running bench across multiple windows.
    if slow { log("[move ] (SLOW) Ctrl+\(targetDesktopIndex) sent — pause \(slowSec)s"); Thread.sleep(forTimeInterval: slowSec) } else { Thread.sleep(forTimeInterval: 0.4) }
    trace("post-ctrl-N", wid: wid, pid: targetPid)

    let up = CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: dragPoint, mouseButton: .left)!
    up.post(tap: .cghidEventTap)
    Thread.sleep(forTimeInterval: 0)       // baseline 0.2; bench OK at 0
    trace("post-mouse-up", wid: wid, pid: targetPid)

    let (_, _, refreshedSpaces) = getSpacesInfo()
    let expectedSpaceId = (targetDesktopIndex <= refreshedSpaces.count) ? refreshedSpaces[targetDesktopIndex - 1] : 0
    let (newSpaces, _) = getWindowSpace(wid)
    log("[move ] after: wid=\(wid) in spaces \(newSpaces) (expected space id \(expectedSpaceId))")
    return newSpaces.contains(expectedSpaceId)
}

/// Self-contained move primitive used by the `helper move` CLI command.
/// Brings the source desktop current via real Ctrl+N, activates + raises
/// the window, then delegates to `dragHeldWindowToDesktop`.
func moveWindowViaDesktopShortcut(wid: Int, targetDesktopIndex: Int) -> Bool {
    let (_, currentSpaceId, allSpaceIds) = getSpacesInfo()

    if targetDesktopIndex < 1 || targetDesktopIndex > 9 {
        log("[move ] target desktop \(targetDesktopIndex) out of range (1-9)")
        return false
    }
    if targetDesktopIndex > allSpaceIds.count {
        log("[move ] target desktop \(targetDesktopIndex) exceeds number of spaces (\(allSpaceIds.count))")
        return false
    }
    let targetSpaceId = allSpaceIds[targetDesktopIndex - 1]
    let (windowSpaces, _) = getWindowSpace(wid)
    if windowSpaces.contains(targetSpaceId) {
        log("[move ] window already in target desktop #\(targetDesktopIndex)")
        return true
    }
    guard let windowSpaceId = windowSpaces.first else {
        log("[move ] window \(wid) has no space assignment")
        return false
    }

    if windowSpaceId != currentSpaceId {
        var spaceIdToIndex: [Int: Int] = [:]
        for (idx, sid) in allSpaceIds.enumerated() { spaceIdToIndex[sid] = idx + 1 }
        guard let sourceDesktopIdx = spaceIdToIndex[windowSpaceId] else {
            log("[move ] window's space \(windowSpaceId) has no desktop index — abort")
            return false
        }
        log("[move ] real switch → Desktop \(sourceDesktopIdx) (window's source) before grabbing...")
        realSwitchToDesktop(sourceDesktopIdx)
    }

    guard let axWindow = findAXWindow(forWid: wid) else { return false }

    var winPid: pid_t = 0
    AXUIElementGetPid(axWindow, &winPid)
    if let app = NSRunningApplication(processIdentifier: winPid) {
        app.activate()
        Thread.sleep(forTimeInterval: 0)   // baseline 0.4; bench OK at 0 (8/8 sequential)
    }
    AXUIElementPerformAction(axWindow, kAXRaiseAction as CFString)
    Thread.sleep(forTimeInterval: 0)       // baseline 0.3; bench OK at 0

    return dragHeldWindowToDesktop(wid: wid, targetDesktopIndex: targetDesktopIndex, axWindow: axWindow)
}
