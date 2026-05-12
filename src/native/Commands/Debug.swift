import CoreGraphics
import Foundation

func debugCommand() {
    let (displayId, currentSpaceId, allSpaceIds) = getSpacesInfo()
    fputs("=== Space Debug ===\n", stderr)
    fputs("Display ID: \(displayId)\n", stderr)
    fputs("All spaces: \(allSpaceIds)\n", stderr)
    fputs("CGS reports current space: \(currentSpaceId)\n", stderr)

    let windowList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    fputs("\nOn-screen windows (layer 0, >100px):\n", stderr)
    for w in windowList {
        guard let layer = w["kCGWindowLayer"] as? Int, layer == 0,
              let owner = w["kCGWindowOwnerName"] as? String,
              let bounds = w["kCGWindowBounds"] as? [String: Any],
              let width = bounds["Width"] as? Double, width > 100,
              let height = bounds["Height"] as? Double, height > 100,
              let wid = w["kCGWindowNumber"] as? Int else { continue }
        let x = Int(bounds["X"] as? Double ?? 0)
        let y = Int(bounds["Y"] as? Double ?? 0)
        let (spaceIds, isAll) = getWindowSpace(wid)
        let spaceStr = isAll ? "all" : "space \(spaceIds)"
        fputs("  \(owner) wid=\(wid) \(spaceStr) pos=[\(x),\(Int(y))] size=[\(Int(width)),\(Int(height))]\n", stderr)
    }

    fputs("\nAX accessible windows:\n", stderr)
    let axPositions = getAXWindowPositions()
    for (wid, info) in axPositions.sorted(by: { $0.key < $1.key }) {
        let (spaceIds, isAll) = getWindowSpace(wid)
        let spaceStr = isAll ? "all" : "space \(spaceIds)"
        fputs("  wid=\(wid) \(spaceStr) pos=\(info.position) size=\(info.size) \"\(info.title.prefix(50))\"\n", stderr)
    }
}
