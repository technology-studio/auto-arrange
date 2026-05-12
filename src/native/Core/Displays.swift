import AppKit
import Foundation

/// AX/CG coordinates: origin at top-left of primary, y increases downward.
/// NSScreen.frame: origin at bottom-left of primary, y increases upward.
/// Convert so AX points can be tested against `NSScreen.frame`.
func nsPointFromAXPoint(_ p: CGPoint) -> CGPoint {
    guard let primary = NSScreen.screens.first else { return p }
    return CGPoint(x: p.x, y: primary.frame.height - p.y)
}

/// NSScreen containing the given AX point. Falls back to the closest
/// screen when the point is on a frame boundary (saved DELL top-left
/// `(-923, -2160)` converts to NS `(-923, 3489)` — exactly DELL's top
/// edge, which `NSPointInRect` rejects under half-open semantics) or
/// off-screen entirely (stash points). Returns nil only if there are
/// no screens at all.
func nsScreenContainingAXPoint(_ axPoint: CGPoint) -> NSScreen? {
    let ns = nsPointFromAXPoint(axPoint)
    let screens = NSScreen.screens
    if let hit = screens.first(where: { NSPointInRect(ns, $0.frame) }) { return hit }
    return screens.min { squaredDistance(ns, to: $0.frame) < squaredDistance(ns, to: $1.frame) }
}

private func squaredDistance(_ p: CGPoint, to r: CGRect) -> CGFloat {
    let cx = max(r.minX, min(p.x, r.maxX))
    let cy = max(r.minY, min(p.y, r.maxY))
    let dx = p.x - cx, dy = p.y - cy
    return dx * dx + dy * dy
}

func getDisplays() -> [[String: Any]] {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
    task.arguments = ["SPDisplaysDataType", "-json"]
    let pipe = Pipe()
    task.standardOutput = pipe
    task.standardError = FileHandle.nullDevice
    try! task.run()
    task.waitUntilExit()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    let profile = try! JSONSerialization.jsonObject(with: data) as! [String: Any]

    var displays: [[String: Any]] = []
    for gpu in (profile["SPDisplaysDataType"] as? [[String: Any]] ?? []) {
        for d in (gpu["spdisplays_ndrvs"] as? [[String: Any]] ?? []) {
            let name = d["_name"] as? String ?? "Unknown"
            let res = d["_spdisplays_resolution"] as? String ?? d["spdisplays_resolution"] as? String ?? ""
            let parts = res.components(separatedBy: " x ")
            let width = Int(parts.first?.trimmingCharacters(in: .whitespaces) ?? "0") ?? 0
            let heightStr = parts.count > 1 ? parts[1].components(separatedBy: " ").first ?? "0" : "0"
            let height = Int(heightStr.trimmingCharacters(in: .whitespaces)) ?? 0
            displays.append(["name": name, "width": width, "height": height])
        }
    }
    return displays
}
