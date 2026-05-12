import ApplicationServices
import Cocoa
import Foundation

let args = CommandLine.arguments
guard args.count >= 2 else {
    fputs("Usage: helper <list [app1 app2 ...]|restore|move <wid> <desktop_index>|debug>\n", stderr)
    exit(1)
}

switch args[1] {
case "list":
    log("[start] list")
    let appFilter = Array(args.dropFirst(2))
    listWindows(appFilter: appFilter)
    log("[end] list")
case "restore":
    log("[start] restore")
    restoreWindows()
    log("[end] restore")
case "debug":
    debugCommand()
case "bench":
    // Ping-pong a single window between its current desktop and one
    // other, N times. Tests sequential-dispatch behaviour without
    // rearranging the whole layout. Window ends back where it started
    // when count is even.
    //   helper bench <wid> <otherDesktop> <count>
    guard args.count >= 5,
          let wid = Int(args[2]),
          let other = Int(args[3]),
          let count = Int(args[4]) else {
        fputs("Usage: helper bench <wid> <otherDesktop> <count>\n", stderr)
        exit(1)
    }
    let (initSpaces, _) = getWindowSpace(wid)
    let (_, _, allSpaceIds) = getSpacesInfo()
    var spaceIdToIndex: [Int: Int] = [:]
    for (idx, sid) in allSpaceIds.enumerated() { spaceIdToIndex[sid] = idx + 1 }
    let startDesktop = spaceIdToIndex[initSpaces.first ?? 0] ?? 1
    print("=== bench wid=\(wid) start=D\(startDesktop) other=D\(other) iterations=\(count) ===")
    fflush(stdout)
    var ok = 0
    var fail = 0
    let started = CFAbsoluteTimeGetCurrent()
    for i in 0..<count {
        let target = (i % 2 == 0) ? other : startDesktop
        let t0 = CFAbsoluteTimeGetCurrent()
        let result = moveWindowViaDesktopShortcut(wid: wid, targetDesktopIndex: target)
        let dt = CFAbsoluteTimeGetCurrent() - t0
        if result { ok += 1 } else { fail += 1 }
        print(String(format: "[bench %02d] → D%d %@ (%.2fs)", i, target, result ? "OK  " : "FAIL", dt))
        fflush(stdout)
    }
    let total = CFAbsoluteTimeGetCurrent() - started
    print(String(format: "=== bench done: %d ok / %d fail in %.2fs (avg %.2fs/move) ===", ok, fail, total, total / Double(count)))
case "menu-watch":
    print("menu-watch: polling every 200ms. Open a popup; line prints only on state change.")
    fflush(stdout)
    var lastVisible = false
    var lastOwner = ""
    while true {
        let m = isContextMenuVisible()
        if m.visible != lastVisible || m.owner != lastOwner {
            print("[\(ts())] menu visible=\(m.visible) owner=\"\(m.owner)\"")
            fflush(stdout)
            lastVisible = m.visible
            lastOwner = m.owner
        }
        Thread.sleep(forTimeInterval: 0.2)
    }
case "move":
    guard args.count >= 4, let wid = Int(args[2]), let desktopIndex = Int(args[3]) else {
        fputs("Usage: helper move <wid> <desktop_index_1_based>\n", stderr)
        exit(1)
    }
    let ok = moveWindowViaDesktopShortcut(wid: wid, targetDesktopIndex: desktopIndex)
    print(ok ? "ok" : "failed")
case "geom":
    // Apply (position, size) to a single window via AX and report verify
    // result. Used to exercise setAXWindowGeometry's cross-display path
    // in isolation. Doesn't change spaces — pure intra-space geometry.
    //   helper geom <wid> <x> <y> <w> <h>
    guard args.count >= 7,
          let wid = Int(args[2]),
          let x = Int(args[3]), let y = Int(args[4]),
          let w = Int(args[5]), let h = Int(args[6]) else {
        fputs("Usage: helper geom <wid> <x> <y> <w> <h>\n", stderr)
        exit(1)
    }
    let ok = axSetWindowGeometryByWid(wid: wid, position: [x, y], size: [w, h])
    print(ok ? "ok" : "failed")
default:
    fputs("Unknown command: \(args[1])\n", stderr)
    exit(1)
}
