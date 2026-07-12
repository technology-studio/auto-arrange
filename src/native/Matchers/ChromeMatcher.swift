import ApplicationServices
import Cocoa
import Foundation

/// Chrome-specific matcher. Fingerprint candidates are the tab URLs unique to
/// a window among currently open Chrome windows, in tab-strip order — leftmost
/// tabs tend to be the longest-lived, so they make the most stable identities.
/// Blacklisted (new-tab/blank) URLs are used only when a window has no other
/// unique tab.
struct ChromeMatcher: AppMatcher {
    let appName = "Google Chrome"
    let bundleId = "com.google.Chrome"

    func computeFingerprints() -> [Int: [String]] {
        let script = """
        try {
          const chrome = Application("Google Chrome");
          const wins = chrome.windows();
          const BLACKLIST = [
            'chrome://newtab/',
            'chrome://new-tab-page/',
            'chrome://startpage/',
            'about:blank',
            ''
          ];
          const isBlacklisted = u => BLACKLIST.indexOf(u) !== -1;
          const urlCounts = {};
          const perWindow = [];
          for (let i = 0; i < wins.length; i++) {
            const w = wins[i];
            try {
              const tabs = w.tabs();
              const urls = tabs.map(t => t.url());
              for (const u of urls) urlCounts[u] = (urlCounts[u] || 0) + 1;
              perWindow.push({ id: w.id(), urls: urls });
            } catch(e) {
              perWindow.push(null);
            }
          }
          const result = [];
          for (const wd of perWindow) {
            if (!wd) continue;
            const unique = wd.urls.filter(u => urlCounts[u] === 1);
            const nonBL = unique.filter(u => !isBlacklisted(u));
            result.push([wd.id, nonBL.length ? nonBL : unique]);
          }
          JSON.stringify(result);
        } catch(e) { '[]'; }
        """
        guard let arr = runJXA(script) as? [Any] else { return [:] }
        var out: [Int: [String]] = [:]
        for item in arr {
            guard let pair = item as? [Any], pair.count >= 2,
                  let id = anyToInt(pair[0]),
                  let urls = pair[1] as? [String] else { continue }
            let candidates = urls.filter { !$0.isEmpty }
            if !candidates.isEmpty { out[id] = candidates }
        }
        return out
    }

    func frontWindowASId() -> Int {
        let script = """
        try {
          const c = Application("Google Chrome");
          const ws = c.windows();
          if (ws.length === 0) { '0' } else { String(ws[0].id()); }
        } catch(e) { '0'; }
        """
        guard let raw = runJXA(script) else { return 0 }
        if let n = raw as? NSNumber { return n.intValue }
        if let s = raw as? String { return Int(s) ?? 0 }
        return 0
    }

    func widByASId() -> [Int: Int] {
        // AX-per-app and chrome.windows() both query Chrome's internal window
        // list, so they enumerate in the same order. AT RESTORE TIME (when
        // windows usually live on a single desktop, post-Chrome-restart) AX
        // returns all of them and pairing by index is reliable.
        // AT SAVE TIME windows are distributed across desktops and AX is
        // space-filtered — use the per-desktop mapping pass instead.
        let asIds = chromeASIdsInOrder()
        let axWids = chromeAXWidsInOrder()
        var out: [Int: Int] = [:]
        let n = min(asIds.count, axWids.count)
        for i in 0..<n {
            out[asIds[i]] = axWids[i]
        }
        return out
    }

    func normalizeAXTitle(_ s: String) -> String {
        let suffix = " - Google Chrome"
        return s.hasSuffix(suffix) ? String(s.dropLast(suffix.count)) : s
    }

    private func chromeASIdsInOrder() -> [Int] {
        let script = """
        try {
          const c = Application("Google Chrome");
          JSON.stringify(c.windows().map(w => String(w.id())));
        } catch(e) { '[]'; }
        """
        guard let arr = runJXA(script) as? [Any] else { return [] }
        return arr.compactMap { anyToInt($0) }
    }

    private func chromeAXWidsInOrder() -> [Int] {
        var wids: [Int] = []
        for app in NSWorkspace.shared.runningApplications
        where app.bundleIdentifier == bundleId {
            let axApp = AXUIElementCreateApplication(app.processIdentifier)
            var winsRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &winsRef) == .success,
                  let windows = winsRef as? [AXUIElement] else { continue }
            for win in windows {
                var wid: CGWindowID = 0
                if _AXUIElementGetWindow(win, &wid) == .success {
                    wids.append(Int(wid))
                }
            }
        }
        return wids
    }
}

// MARK: - JXA helpers (small enough to live next to the only matcher that uses them)

func runJXA(_ script: String) -> Any? {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    task.arguments = ["-l", "JavaScript", "-e", script]
    let pipe = Pipe()
    task.standardOutput = pipe
    task.standardError = FileHandle.nullDevice
    guard (try? task.run()) != nil else { return nil }
    task.waitUntilExit()

    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    guard let str = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) else {
        return nil
    }
    if let jsonData = str.data(using: .utf8),
       let parsed = try? JSONSerialization.jsonObject(with: jsonData, options: [.fragmentsAllowed]) {
        return parsed
    }
    return str
}

func anyToInt(_ v: Any) -> Int? {
    if let n = v as? NSNumber { return n.intValue }
    if let s = v as? String { return Int(s) }
    return nil
}
