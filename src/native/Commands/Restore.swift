import ApplicationServices
import Cocoa
import CoreGraphics
import Foundation

// MARK: - Public entry

func restoreWindows() {
    guard let ctx = parseRestoreInput() else {
        fputs("ERROR: Invalid input JSON\n", stderr)
        exit(1)
    }
    let result = executeRestoreLoop(ctx)
    emitRestoreResult(result)
}

// MARK: - Types

struct LayoutEntry {
    let index: Int
    let app: String
    let title: String
    let savedDesktop: Int
    let savedPos: [Int]
    let savedSize: [Int]
    let isAllSpaces: Bool
    let savedWid: Int
    let fingerprint: String?
}

struct RestoreContext {
    let entries: [LayoutEntry]
    let titleRegexes: [String: NSRegularExpression]
    let allSpaceIds: [Int]
    let startingDesktopIdx: Int
    let widToApp: [Int: String]
    let activeMatchers: [AppMatcher]
    let fingerprintsByApp: [String: [Int: String]]
}

struct Match {
    let currentWid: Int
    let kind: String   // "wid" | "title" | "fingerprint"
}

struct DesktopPlan {
    let dispatch: [(entryIndex: Int, wid: Int, target: Int)]
    let stayHere:  [(entryIndex: Int, wid: Int)]
}

struct RestoreResult {
    var restored = 0
    var warned = 0
    var missing = 0
    var details: [[String: Any]] = []
}

// Coordinate where stashed windows pile up while a target is being
// dispatched. Off the top-left work area; doesn't matter visually since
// they are restored to original positions immediately after.
let stashPoint = CGPoint(x: 1500, y: 100)

// Coordinate where a to-be-dispatched window is parked so the title-bar
// click is unambiguous (not overlapping any stashed sibling). y > menu
// bar so the title bar isn't clipped.
let dispatchSlot = CGPoint(x: 0, y: 30)

// MARK: - Input parsing

func parseRestoreInput() -> RestoreContext? {
    let inputData = FileHandle.standardInput.readDataToEndOfFile()
    guard let input = try? JSONSerialization.jsonObject(with: inputData) as? [String: Any],
          let raw = input["windows"] as? [[String: Any]] else { return nil }

    let titleRegexes = compileRegexes(input["titleRegexes"] as? [String: String] ?? [:])
    let entries = parseLayoutEntries(raw)

    let (_, currentSpaceId, allSpaceIds) = getSpacesInfo()
    var spaceIdToIndex: [Int: Int] = [:]
    for (idx, sid) in allSpaceIds.enumerated() { spaceIdToIndex[sid] = idx + 1 }
    let startingIdx = spaceIdToIndex[currentSpaceId] ?? 1

    let widToApp = enumerateCGOwners()
    let presentApps = Set(widToApp.values)
    let activeMatchers = AppMatcherRegistry.matchers.values.filter { presentApps.contains($0.appName) }
    var fingerprintsByApp: [String: [Int: String]] = [:]
    for m in activeMatchers {
        fingerprintsByApp[m.appName] = m.computeFingerprints()
        log("[restore] \(m.appName): \(fingerprintsByApp[m.appName]?.count ?? 0) fingerprint(s) precomputed")
    }

    return RestoreContext(
        entries: entries,
        titleRegexes: titleRegexes,
        allSpaceIds: allSpaceIds,
        startingDesktopIdx: startingIdx,
        widToApp: widToApp,
        activeMatchers: activeMatchers,
        fingerprintsByApp: fingerprintsByApp
    )
}

func compileRegexes(_ input: [String: String]) -> [String: NSRegularExpression] {
    var out: [String: NSRegularExpression] = [:]
    for (app, pat) in input {
        do { out[app] = try NSRegularExpression(pattern: pat, options: []) }
        catch {
            log("[restore] WARN: invalid titleRegex for \(app) (\(pat)): \(error.localizedDescription)")
        }
    }
    return out
}

func parseLayoutEntries(_ raw: [[String: Any]]) -> [LayoutEntry] {
    return raw.enumerated().map { (i, w) in
        LayoutEntry(
            index: i,
            app: w["app"] as? String ?? "",
            title: w["title"] as? String ?? "",
            savedDesktop: w["desktopIndex"] as? Int ?? 0,
            savedPos: w["position"] as? [Int] ?? [0, 0],
            savedSize: w["size"] as? [Int] ?? [0, 0],
            isAllSpaces: w["isAllSpaces"] as? Bool ?? false,
            savedWid: w["windowId"] as? Int ?? 0,
            fingerprint: w["fingerprint"] as? String
        )
    }
}

func enumerateCGOwners() -> [Int: String] {
    var out: [Int: String] = [:]
    let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
    for w in list {
        if let wid = w["kCGWindowNumber"] as? Int,
           let owner = w["kCGWindowOwnerName"] as? String {
            out[wid] = owner
        }
    }
    return out
}

// MARK: - Title key

func stableTitleKey(app: String, title: String, regexes: [String: NSRegularExpression]) -> String {
    guard let re = regexes[app] else { return title }
    let range = NSRange(title.startIndex..., in: title)
    guard let m = re.firstMatch(in: title, options: [], range: range),
          m.numberOfRanges >= 2,
          let cap = Range(m.range(at: 1), in: title) else { return title }
    return String(title[cap])
}

// MARK: - Matching

func matchEntriesOnDesktop(
    ctx: RestoreContext,
    axHere: [Int: (position: [Int], size: [Int], title: String)],
    matched: inout [Int: Match]
) {
    matchByTitle(ctx: ctx, axHere: axHere, matched: &matched)
    matchByFingerprint(ctx: ctx, axHere: axHere, matched: &matched)
}

func matchByTitle(
    ctx: RestoreContext,
    axHere: [Int: (position: [Int], size: [Int], title: String)],
    matched: inout [Int: Match]
) {
    var titleToWid: [String: Int] = [:]
    for (wid, info) in axHere {
        guard let app = ctx.widToApp[wid], !info.title.isEmpty else { continue }
        let key = "\(app)|\(stableTitleKey(app: app, title: info.title, regexes: ctx.titleRegexes))"
        if titleToWid[key] == nil { titleToWid[key] = wid }
    }

    var usedWids = Set(matched.values.map { $0.currentWid })
    for (i, entry) in ctx.entries.enumerated() where matched[i] == nil {
        let key = "\(entry.app)|\(stableTitleKey(app: entry.app, title: entry.title, regexes: ctx.titleRegexes))"
        guard let wid = titleToWid[key], !usedWids.contains(wid) else { continue }
        matched[i] = Match(currentWid: wid, kind: "title")
        usedWids.insert(wid)
        log("[match] \(entry.app) wid \(entry.savedWid)→\(wid) by title \"\(entry.title.prefix(50))\"")
    }
}

func matchByFingerprint(
    ctx: RestoreContext,
    axHere: [Int: (position: [Int], size: [Int], title: String)],
    matched: inout [Int: Match]
) {
    for matcher in ctx.activeMatchers {
        let widsOfApp = axHere.keys.filter { ctx.widToApp[$0] == matcher.appName }
        if widsOfApp.isEmpty { continue }
        let widToFp = resolveFingerprintsByRaising(matcher: matcher, wids: Array(widsOfApp), ctx: ctx)
        applyFingerprintMatches(matcher: matcher, widToFp: widToFp, ctx: ctx, matched: &matched)
    }
}

/// For each AX-visible window of this matcher's app on the current
/// desktop, AX-raise it and ask `frontWindowASId()` — the window we just
/// raised becomes front, so its AS-id resolves to a fingerprint. This
/// lets us pair every window's wid to its fingerprint, not just the
/// natural front (which only resolves one window per desktop).
func resolveFingerprintsByRaising(
    matcher: AppMatcher,
    wids: [Int],
    ctx: RestoreContext
) -> [Int: String] {
    var out: [Int: String] = [:]
    let fingerprints = ctx.fingerprintsByApp[matcher.appName] ?? [:]
    for wid in wids {
        guard let ax = findAXWindow(forWid: wid) else { continue }
        AXUIElementPerformAction(ax, kAXRaiseAction as CFString)
        Thread.sleep(forTimeInterval: 0.12)
        let frontId = matcher.frontWindowASId()
        guard frontId > 0, let fp = fingerprints[frontId], !fp.isEmpty else { continue }
        out[wid] = fp
    }
    return out
}

func applyFingerprintMatches(
    matcher: AppMatcher,
    widToFp: [Int: String],
    ctx: RestoreContext,
    matched: inout [Int: Match]
) {
    var usedWids = Set(matched.values.map { $0.currentWid })
    for (wid, fp) in widToFp {
        if usedWids.contains(wid) { continue }
        for (i, entry) in ctx.entries.enumerated() where matched[i] == nil {
            if entry.app == matcher.appName && entry.fingerprint == fp {
                matched[i] = Match(currentWid: wid, kind: "fingerprint")
                usedWids.insert(wid)
                log("[match] \(entry.app) wid \(entry.savedWid)→\(wid) by fingerprint \"\(fp.prefix(50))\"")
                break
            }
        }
    }
}

// MARK: - Per-desktop planning

func planForDesktop(
    desktopIdx: Int,
    ctx: RestoreContext,
    axHere: [Int: (position: [Int], size: [Int], title: String)],
    matched: [Int: Match],
    dispatched: Set<Int>
) -> DesktopPlan {
    let widsHere = Set(axHere.keys)
    var dispatch: [(Int, Int, Int)] = []
    var stay: [(Int, Int)] = []
    for (i, m) in matched {
        if dispatched.contains(i) { continue }
        if !widsHere.contains(m.currentWid) { continue }
        let entry = ctx.entries[i]
        if entry.isAllSpaces || entry.savedDesktop == desktopIdx {
            stay.append((i, m.currentWid))
        } else {
            dispatch.append((i, m.currentWid, entry.savedDesktop))
        }
    }
    return DesktopPlan(dispatch: dispatch, stayHere: stay)
}

// MARK: - Stash + dispatch primitives

/// Stash every wid in `wids` (except the dispatch target) at a single
/// fixed point. The target keeps its current position so the click can
/// land on its original title bar — moving it into a "unique slot" risks
/// macOS clamping its size when the target is DELL-sized and the slot is
/// on the laptop screen, which then overlaps siblings that didn't fully
/// stash. Idempotent: safe to call before each dispatch in a batch.
func stashSiblings(wids: [Int], except target: Int) {
    for wid in wids where wid != target {
        axSetWindowPosition(wid: wid, to: stashPoint)
    }
    Thread.sleep(forTimeInterval: 0.25)
}

/// Move one window cross-desktop and apply its saved geometry on the
/// target. Caller must already be on the source desktop with siblings
/// stashed and the target left at its original position. Returns to
/// source for the next dispatch.
func dispatchOneWindow(
    wid: Int,
    targetDesktopIdx: Int,
    savedPos: [Int],
    savedSize: [Int],
    sourceDesktopIdx: Int
) -> Bool {
    guard let ax = findAXWindow(forWid: wid) else { return false }
    var pid: pid_t = 0
    AXUIElementGetPid(ax, &pid)
    trace("dispatch-start", wid: wid, pid: pid)
    if let app = NSRunningApplication(processIdentifier: pid) {
        app.activate()
        Thread.sleep(forTimeInterval: 0.3)
        trace("post-activate", wid: wid, pid: pid)
    }
    AXUIElementPerformAction(ax, kAXRaiseAction as CFString)
    Thread.sleep(forTimeInterval: 0.3)
    trace("post-raise", wid: wid, pid: pid)

    let carried = dragHeldWindowToDesktop(wid: wid, targetDesktopIndex: targetDesktopIdx, axWindow: ax)
    trace("post-drag-Ctrl carried=\(carried)", wid: wid, pid: pid)
    if carried {
        _ = axSetWindowGeometryByWid(wid: wid, position: savedPos, size: savedSize)
        trace("post-saved-geom", wid: wid)
    }
    realSwitchToDesktop(sourceDesktopIdx)
    trace("post-return-to-source", wid: wid, pid: pid)
    return carried
}

/// After dispatches: layout windows that stay get saved geometry; everyone
/// else gets restored to its pre-stash snapshot.
func restorePositionsOnCurrentDesktop(
    snapshot: [Int: (pos: [Int], size: [Int])],
    stay: [(entryIndex: Int, wid: Int)],
    movedWids: Set<Int>,
    ctx: RestoreContext
) -> (restored: Int, warned: Int) {
    var restored = 0
    var warned = 0
    let stayEntryByWid = Dictionary(uniqueKeysWithValues: stay.map { ($0.wid, $0.entryIndex) })

    for (wid, snap) in snapshot {
        if movedWids.contains(wid) { continue }
        if let entryI = stayEntryByWid[wid] {
            let e = ctx.entries[entryI]
            if axSetWindowGeometryByWid(wid: wid, position: e.savedPos, size: e.savedSize) {
                restored += 1
            } else {
                warned += 1
                log("[WARN] \(e.app) wid=\(wid) → could not set saved geometry")
            }
        } else {
            // Untracked window we displaced during stash — return it home.
            _ = axSetWindowGeometryByWid(wid: wid, position: snap.pos, size: snap.size)
        }
    }
    return (restored, warned)
}

// MARK: - Main loop

func executeRestoreLoop(_ ctx: RestoreContext) -> RestoreResult {
    var result = RestoreResult()
    var matched: [Int: Match] = [:]
    var dispatched: Set<Int> = []

    // Wid pre-match: free (CG is global, no visit). Critical for apps
    // without a fingerprint matcher and unstable titles (e.g. iTerm2 — its
    // title changes every command, so post-restart wid is the only stable
    // identifier). Apps that restart frequently (Chrome) won't match here
    // and fall through to fingerprint resolution.
    let liveWids = Set(ctx.widToApp.keys)
    for (i, e) in ctx.entries.enumerated() {
        if liveWids.contains(e.savedWid) {
            matched[i] = Match(currentWid: e.savedWid, kind: "wid")
            log("[match] \(e.app) wid \(e.savedWid) by wid (alive)")
        }
    }

    let totalDesktops = ctx.allSpaceIds.count
    for d in 1...totalDesktops {
        if everythingProcessed(ctx: ctx, matched: matched, dispatched: dispatched) { break }
        log("[restore] Visit Desktop \(d)")
        realSwitchToDesktop(d)
        processDesktop(desktopIdx: d, ctx: ctx, matched: &matched, dispatched: &dispatched, result: &result)
    }

    realSwitchToDesktop(ctx.startingDesktopIdx)
    fixCompositor()

    finalizeDetails(ctx: ctx, matched: matched, result: &result)
    return result
}

func processDesktop(
    desktopIdx: Int,
    ctx: RestoreContext,
    matched: inout [Int: Match],
    dispatched: inout Set<Int>,
    result: inout RestoreResult
) {
    let axHere = getAXWindowPositions()
    matchEntriesOnDesktop(ctx: ctx, axHere: axHere, matched: &matched)
    let plan = planForDesktop(desktopIdx: desktopIdx, ctx: ctx, axHere: axHere, matched: matched, dispatched: dispatched)

    if plan.dispatch.isEmpty && plan.stayHere.isEmpty { return }

    let snapshot: [Int: (pos: [Int], size: [Int])] = axHere.mapValues { (pos: $0.position, size: $0.size) }

    trace("d\(desktopIdx) plan", wids: plan.dispatch.map { $0.wid } + plan.stayHere.map { $0.wid })
    if !plan.dispatch.isEmpty {
        let widsHereList = Array(axHere.keys)
        for (idx, op) in plan.dispatch.enumerated() {
            var opPid: pid_t = 0
            if let opAx = findAXWindow(forWid: op.wid) { AXUIElementGetPid(opAx, &opPid) }
            trace("d\(desktopIdx) op#\(idx) start", wid: op.wid, pid: opPid)
            // Always place target at a known click-friendly position
            // (laptop top-left, below menu bar) before clicking. Avoids
            // landing the click on the stash point if the snapshot already
            // captured a stashed position.
            axSetWindowPosition(wid: op.wid, to: CGPoint(x: 0, y: 44))
            Thread.sleep(forTimeInterval: 0.15)
            trace("d\(desktopIdx) op#\(idx) post-place-at-known", wid: op.wid, pid: opPid)

            stashSiblings(wids: widsHereList, except: op.wid)
            trace("d\(desktopIdx) op#\(idx) post-stash", wid: op.wid, pid: opPid)
            if idx > 0 { Thread.sleep(forTimeInterval: 0.4) }
            let entry = ctx.entries[op.entryIndex]
            let ok = dispatchOneWindow(
                wid: op.wid,
                targetDesktopIdx: op.target,
                savedPos: entry.savedPos,
                savedSize: entry.savedSize,
                sourceDesktopIdx: desktopIdx
            )
            trace("d\(desktopIdx) op#\(idx) after-dispatch ok=\(ok)", wid: op.wid, pid: opPid)
            if ok {
                dispatched.insert(op.entryIndex)
                result.restored += 1
            } else {
                result.warned += 1
                log("[dispatch] FAILED \(entry.app) wid=\(op.wid) → desktop #\(op.target)")
            }
        }
    }

    let movedWids = Set(plan.dispatch.map { $0.wid })
    let (r, w) = restorePositionsOnCurrentDesktop(
        snapshot: snapshot, stay: plan.stayHere, movedWids: movedWids, ctx: ctx
    )
    result.restored += r
    result.warned += w
    for s in plan.stayHere { dispatched.insert(s.entryIndex) }
}

func everythingProcessed(ctx: RestoreContext, matched: [Int: Match], dispatched: Set<Int>) -> Bool {
    if matched.count < ctx.entries.count { return false }
    for i in matched.keys {
        if !dispatched.contains(i) { return false }
    }
    return true
}

func finalizeDetails(ctx: RestoreContext, matched: [Int: Match], result: inout RestoreResult) {
    // Per-app counts: saved entries vs. currently-alive windows (CG-global,
    // space-agnostic). Used to classify why a missing entry didn't match.
    var savedCountByApp: [String: Int] = [:]
    for e in ctx.entries { savedCountByApp[e.app, default: 0] += 1 }
    var currentCountByApp: [String: Int] = [:]
    for app in ctx.widToApp.values { currentCountByApp[app, default: 0] += 1 }

    for (i, e) in ctx.entries.enumerated() {
        if let m = matched[i] {
            result.details.append([
                "app": e.app, "title": e.title, "matchedBy": m.kind,
                "desktop": e.savedDesktop, "newWid": m.currentWid
            ])
        } else {
            result.missing += 1
            let reason = classifyMissing(
                entry: e,
                savedCount: savedCountByApp[e.app] ?? 0,
                currentCount: currentCountByApp[e.app] ?? 0
            )
            result.details.append([
                "app": e.app, "title": e.title,
                "matchedBy": "none", "missingReason": reason
            ])
            log("[SKIP] \(e.app) \"\(e.title.prefix(50))\" — \(reason)")
        }
    }
}

/// Classify why a saved entry produced no match:
///   "app-not-running" — the app has zero current windows.
///   "window-closed"   — app is running with fewer windows than the layout
///                       saved, so at least some were closed by the user.
///   "no-match"        — current window count ≥ saved; matching itself failed
///                       (e.g., title volatility on iTerm2 with no
///                       fingerprint matcher).
private func classifyMissing(entry: LayoutEntry, savedCount: Int, currentCount: Int) -> String {
    if currentCount == 0 { return "app-not-running" }
    if currentCount < savedCount { return "window-closed" }
    return "no-match"
}

// MARK: - Output

func emitRestoreResult(_ r: RestoreResult) {
    let out: [String: Any] = [
        "restored": r.restored,
        "warned": r.warned,
        "missing": r.missing,
        "details": r.details
    ]
    let json = try! JSONSerialization.data(withJSONObject: out)
    FileHandle.standardOutput.write(json)
}
