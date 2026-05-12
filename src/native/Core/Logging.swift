import ApplicationServices
import Cocoa
import CoreGraphics
import Foundation

let startTime = CFAbsoluteTimeGetCurrent()
let debugEnabled = ProcessInfo.processInfo.environment["AA_DEBUG"] == "1"

// Namespaced trace flag — like the npm `debug` package. Enable via
// `AA_TRACE=ns1,ns2` (or `*` for all). Unset/empty → trace calls are
// near-noop (one Set lookup or bool check). Used for developer-only
// instrumentation (window state dumps, popup probes) that's far too
// noisy for normal --debug runs but needed when diagnosing regressions.
private let traceEnv = ProcessInfo.processInfo.environment["AA_TRACE"] ?? ""
private let traceWildcard = traceEnv.contains("*")
private let traceSet: Set<String> = Set(
    traceEnv.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
)

@inline(__always)
func traceEnabled(_ namespace: String) -> Bool {
    return traceWildcard || traceSet.contains(namespace)
}

func ts() -> String {
    let elapsed = CFAbsoluteTimeGetCurrent() - startTime
    return String(format: "%06.3f", elapsed)
}

func log(_ msg: String) {
    if debugEnabled {
        fputs("  [\(ts())] \(msg)\n", stderr)
    }
}

/// Single trace checkpoint — bundles every developer-only diagnostic at a
/// gesture step into one call site. Each diagnostic is gated on its own
/// `AA_TRACE=<ns>` flag, so unused namespaces stay near-noop.
///
///   trace("post-raise", wid: w, pid: p)         // dump + menu probe
///   trace("d3 plan", wids: planWids)            // bulk dump
///   trace("post-ctrl-N", pid: targetPid)        // menu probe only
@inline(__always)
func trace(_ label: String, wid: Int? = nil, pid: pid_t? = nil, wids: [Int]? = nil) {
    let dumpOn = traceEnabled("dump")
    let menuOn = traceEnabled("menu")
    if !dumpOn && !menuOn { return }
    if dumpOn, let wid = wid { dump(label, wid: wid) }
    if dumpOn, let wids = wids { dumpAll(label, wids: wids) }
    if menuOn, let pid = pid { probeMenu(label, pid: pid) }
}

/// Compact one-line state dump for a wid: space, pos, size, title prefix.
/// Gated on `AA_TRACE=dump`. No-op when the namespace isn't enabled.
func dump(_ label: String, wid: Int) {
    if !traceEnabled("dump") { return }
    let (spaces, _) = getWindowSpace(wid)
    guard let ax = findAXWindow(forWid: wid) else {
        fputs("  [\(ts())] [dump] \(label) wid=\(wid) space=\(spaces) <not-AX-here>\n", stderr)
        return
    }
    var posRef: CFTypeRef?
    var sizeRef: CFTypeRef?
    var titleRef: CFTypeRef?
    AXUIElementCopyAttributeValue(ax, kAXPositionAttribute as CFString, &posRef)
    AXUIElementCopyAttributeValue(ax, kAXSizeAttribute as CFString, &sizeRef)
    AXUIElementCopyAttributeValue(ax, kAXTitleAttribute as CFString, &titleRef)
    var p = CGPoint.zero
    var s = CGSize.zero
    if let pv = posRef { AXValueGetValue(pv as! AXValue, .cgPoint, &p) }
    if let sv = sizeRef { AXValueGetValue(sv as! AXValue, .cgSize, &s) }
    let title = (titleRef as? String) ?? ""
    fputs("  [\(ts())] [dump] \(label) wid=\(wid) space=\(spaces) pos=[\(Int(p.x)),\(Int(p.y))] size=[\(Int(s.width)),\(Int(s.height))] \"\(title.prefix(40))\"\n", stderr)
}

/// Bulk dump for a set of wids — one per line, same format as `dump`.
/// Gated on `AA_TRACE=dump`.
func dumpAll(_ label: String, wids: [Int]) {
    if !traceEnabled("dump") { return }
    fputs("  [\(ts())] [dump] === \(label) (\(wids.count) wids) ===\n", stderr)
    for w in wids { dump(label, wid: w) }
}

/// Probe for an open popup/context menu. Pass `pid` to scope to a single
/// app — apps like Wispr Flow keep permanent layer>0 floats. Gated on
/// `AA_TRACE=menu`.
func probeMenu(_ label: String, pid: pid_t? = nil) {
    if !traceEnabled("menu") { return }
    let m = isContextMenuVisible(pid: pid)
    if m.visible {
        fputs("  [\(ts())] [menu] !! CONTEXT MENU OPEN at \(label) (owner=\(m.owner))\n", stderr)
    }
}
