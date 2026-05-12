import CoreGraphics
import Foundation

struct CGWindowInfo {
    let app: String
    let windowId: Int
    let spaceId: Int
    let isAllSpaces: Bool
}

/// Save command: enumerate windows across all desktops and emit JSON.
/// Uses a mapping pass — visits each desktop via Ctrl+N, captures AX positions,
/// and asks every registered AppMatcher for the front-window-id on that
/// desktop. Pairs fingerprint → CG-wid via spatial coincidence (no AS↔CG
/// order-pairing, which is unreliable across spaces).
func listWindows(appFilter: [String]) {
    let (_, currentSpaceId, allSpaceIds) = getSpacesInfo()
    let displays = getDisplays()

    let cgWindows = enumerateCGWindows(appFilter: appFilter)
    let spacesNeeded = Set(cgWindows.filter { !$0.isAllSpaces && (appFilter.isEmpty || appFilter.contains($0.app)) }.map { $0.spaceId })

    var spaceIdToIndex: [Int: Int] = [:]
    for (idx, sid) in allSpaceIds.enumerated() {
        spaceIdToIndex[sid] = idx + 1
    }

    // Pre-compute fingerprints for every app present that has a registered matcher.
    let presentApps = Set(cgWindows.map { $0.app })
    let activeMatchers: [AppMatcher] = AppMatcherRegistry.matchers.values.filter { presentApps.contains($0.appName) }
    var fingerprintsByApp: [String: [Int: String]] = [:]
    for matcher in activeMatchers {
        fingerprintsByApp[matcher.appName] = matcher.computeFingerprints()
        log("[list] \(matcher.appName): pre-computed \(fingerprintsByApp[matcher.appName]?.count ?? 0) fingerprint(s)")
    }

    // Mapping pass via Ctrl+N.
    var allAXPositions: [Int: (position: [Int], size: [Int], title: String)] = [:]
    var fingerprintByWid: [Int: String] = [:]

    let desktopsNeeded = Set(spacesNeeded.compactMap { spaceIdToIndex[$0] })
    let currentDesktopIndex = spaceIdToIndex[currentSpaceId] ?? 1
    let otherDesktops = desktopsNeeded.sorted().filter { $0 != currentDesktopIndex }
    log("[list] Mapping pass: visit \(otherDesktops.count) other desktop(s) via Ctrl+N, then return to \(currentDesktopIndex)")

    func captureCurrentDesktop(_ desktopIdx: Int) {
        let pos = getAXWindowPositions()
        allAXPositions.merge(pos) { _, new in new }

        for matcher in activeMatchers {
            let widsHere = pos.keys.filter { wid in
                cgWindows.contains(where: { $0.windowId == wid && $0.app == matcher.appName })
            }
            if widsHere.isEmpty { continue }

            let frontId = matcher.frontWindowASId()
            guard frontId > 0,
                  let fp = fingerprintsByApp[matcher.appName]?[frontId],
                  !fp.isEmpty else { continue }

            if widsHere.count == 1 {
                fingerprintByWid[widsHere.first!] = fp
                log("[list] Desktop \(desktopIdx): \(matcher.appName) wid=\(widsHere.first!) ↔ \(fp)")
            } else {
                log("[list] Desktop \(desktopIdx): \(widsHere.count) \(matcher.appName) windows here; only front identified, others unfingerprinted")
            }
        }
    }

    for desktopIdx in otherDesktops {
        log("[list] Real switch → Desktop \(desktopIdx)")
        realSwitchToDesktop(desktopIdx)
        captureCurrentDesktop(desktopIdx)
    }
    if !otherDesktops.isEmpty {
        log("[list] Real switch → Desktop \(currentDesktopIndex) (back to original)")
        realSwitchToDesktop(currentDesktopIndex)
    }
    captureCurrentDesktop(currentDesktopIndex)

    // Build output.
    var windows: [[String: Any]] = []
    for cg in cgWindows {
        guard let ax = allAXPositions[cg.windowId] else { continue }
        let desktopIndex = cg.isAllSpaces ? 0 : (spaceIdToIndex[cg.spaceId] ?? 0)
        var entry: [String: Any] = [
            "app": cg.app,
            "windowId": cg.windowId,
            "title": ax.title,
            "position": ax.position,
            "size": ax.size,
            "desktopIndex": desktopIndex,
            "isAllSpaces": cg.isAllSpaces
        ]
        if let fp = fingerprintByWid[cg.windowId] {
            entry["fingerprint"] = fp
        }
        windows.append(entry)
    }

    let output: [String: Any] = [
        "displays": displays,
        "windows": windows
    ]
    let json = try! JSONSerialization.data(withJSONObject: output, options: .prettyPrinted)
    FileHandle.standardOutput.write(json)
}

func enumerateCGWindows(appFilter: [String]) -> [CGWindowInfo] {
    let windowList = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
    var result: [CGWindowInfo] = []
    for w in windowList {
        guard let layer = w["kCGWindowLayer"] as? Int, layer == 0,
              let owner = w["kCGWindowOwnerName"] as? String,
              let bounds = w["kCGWindowBounds"] as? [String: Any],
              let width = bounds["Width"] as? Double, width > 100,
              let height = bounds["Height"] as? Double, height > 100,
              let wid = w["kCGWindowNumber"] as? Int else { continue }
        let (spaceIds, isAllSpaces) = getWindowSpace(wid)
        if spaceIds.isEmpty { continue }
        let spaceId = isAllSpaces ? 0 : (spaceIds.first ?? 0)
        result.append(CGWindowInfo(app: owner, windowId: wid, spaceId: spaceId, isAllSpaces: isAllSpaces))
    }
    return result
}
