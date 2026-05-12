# auto-arrange — Session Context

CLI that saves and restores macOS window positions across multiple desktops (Spaces) and monitors. Setup: built-in laptop display + DELL U2718Q above, "Displays have separate Spaces" disabled (each Space spans both monitors). Run `aa-save` when arranged, `aa-restore` after a Chrome/system restart.

Status: working. Save correctly captures `localhost:N → desktop#N` per the user's tab-URL convention; restore moves windows back via mouse-down + Ctrl+\<N\>.

## Where to read

- [ARCHITECTURE.md](./ARCHITECTURE.md) — file layout, save/restore flow, non-obvious patterns. Read first.
- [CLAUDE.md](./CLAUDE.md) — conventions for Claude (keep ARCHITECTURE.md current; don't add app-specific branches to Commands/; test small).
- The code itself for details — don't infer from this doc.

## Required manual setup (one-time, called out in README too)

1. **Accessibility** for the helper binary (System Settings → Privacy & Security → Accessibility).
2. **"Switch to Desktop 1..N"** shortcuts enabled (System Settings → Keyboard → Keyboard Shortcuts → Mission Control). Off by default. Bound to Ctrl+\<N\>. Required for the save mapping pass and for restore's cross-space moves.
3. **Automation** permission to control Google Chrome (prompts on first save).
4. **"Displays have separate Spaces"** disabled.

## Failed / abandoned approaches (don't re-try without new info)

| Attempt | Why it failed |
|---|---|
| `CGSAddWindowsToSpaces` / `CGSRemoveWindowsFromSpaces` | Silently no-ops with full SIP on macOS 15. |
| `SLSMoveWindowsToManagedSpace` (yabai pre-14.5 path) | Broken in macOS 14.5+. |
| `SLSSpaceSetCompatID` + `SLSSetWindowListWorkspace` (yabai 14.5+ path) | Linked but didn't move the window. yabai's path also requires `mach_inject` into Dock with SIP partial-disable. |
| Synthetic mouse drag of title bar to screen edge | macOS doesn't trigger "carry window across spaces" for synthetic drags. Window moves within current screen but no space switch. |
| Synthetic Ctrl+Right while holding the window | Switches space but window stays behind. Only Ctrl+\<N\> "Switch to Desktop N" carries the held window. |
| Mission Control AX inspection | Mission Control UI is not exposed via AX — only the Dock bar shows up. |
| CG `kCGWindowName` for window titles | Per-binary Screen Recording permission; came back empty for other apps' windows even with permission granted. We use AX titles instead. |
| AS↔CG window pairing by Z-order index | Chrome's AS Z-order ≠ CG enumeration order once windows span desktops. Replaced with a Ctrl+N mapping pass at save (visit each desktop, ask the matcher for the front AS-id, pair to the AX-visible wid). |
| AS↔CG pairing by `(bounds, active-tab title)` | Works only when the group is a singleton. Two windows with identical bounds+title (e.g. two "Calendar" Chrome windows on different desktops) still scramble. The mapping pass is the actual fix. |

## Lessons learned (durable)

- **Verify, don't trust return values, for SIP/private APIs.** `SLSMoveWindowsToManagedSpace`, `CGSAddWindowsToSpaces`, etc. return success while doing nothing. Always confirm with `CGSCopySpacesForWindows`.
- **"Done" code that wasn't run is broken code.** Always exercise a new path end-to-end before reporting done — even on a single test window via `--wid`.
- **Test in the smallest possible scope first.** `aa-save -- --wid N`, `aa-restore -- --wid N`, `src/helper move <wid> <desktop>`, `src/helper bench <wid> <other> <count>`. Don't run full restore to validate one-line changes.
- **Don't conflate problems.** A "window doesn't move" symptom can be three independent issues stacked: wrong API, owning app not activated above iTerm, wrong key binding. Isolate each.
- **macOS visual desyncs require a real event to clear.** `CGSManagedDisplaySetCurrentSpace` updates space metadata but not the compositor; only a Dock-mediated transition (osascript-driven Ctrl+\<N\> or Ctrl+arrow) actually redraws.
- **Coordinate systems are easy to mix up.** CG returns space-offset global coords; AX returns screen-relative. Stick to AX for save/restore.
- **Per-binary TCC permissions are non-obvious.** Granting Screen Recording to one binary doesn't extend to a recompiled helper. If a permission "should" work but doesn't, verify it's granted to the *exact* binary.
- **Read comparable tools' issue trackers first.** Hammerspoon issue #3698 (Sequoia) and yabai source had the title-bar-grab + Ctrl+\<N\> approach long before we re-derived it.
- **Cron is the wrong runner for save** — the mapping pass cycles desktops visibly. Trigger on hotkey, dock-icon-click, or manual; never scheduled.

## Drag-and-carry mechanic (Sequoia, current implementation in `dragHeldWindowToDesktop`)

- **Click coord: pos.x + 80, pos.y + 12.** y+2 hits the resize edge; y+4 onward hits Chrome's tab strip (drag selects a tab, doesn't carry the window). x ≤ 70 hits traffic-light buttons. The (~70..90, ~8..20) gap between buttons and the first tab is the safe drag region for Chrome AND native apps. Empirically discovered + matches Hammerspoon community workaround.
- **Sequence: clearCtrl keyUp → mouseDown → 1-px drag → keyDown Ctrl+N → keyUp Ctrl+N → mouseUp.** The 1-px drag (not multi-step) is what makes macOS classify the gesture as a window-carry; bigger/multi-step drags get re-classified as cursor moves or tab drags.
- **Pinned timing:** post-drag 150 ms, post-Ctrl+\<N\> 400 ms (community range 400–600 ms). Below 400 ms the carry transition doesn't complete and the window stays behind. Other sleeps (post-mouseUp, post-clearCtrl, post-activate, post-raise) tested down to 0 with no regression — annotated in code with their original baseline.
- **Sequential dispatches need an explicit Ctrl keyUp before each mouse-down.** Otherwise the previous Ctrl+\<N\>'s modifier state leaks into the next mouseDown → Chrome reads it as Ctrl+click → context menu opens → carry gesture aborts. Symptom: first dispatch from a desktop carries fine; second/third/etc. silently fail with a context menu visible. Fix lives at the top of `dragHeldWindowToDesktop`.
- **Stash-except-target before each click.** All siblings of the target on the source desktop must be moved out of the way (we use a single fixed off-screen point), and the target placed at a known click-friendly position (0, 44 — laptop top-left, below menu bar). Prevents the click from landing on a stacked sibling when multiple windows of the same app share coords.
- **Per-desktop fingerprint resolution via `resolveFingerprintsByRaising`.** Old code only fingerprinted the front window (`widsHere.count == 1` guard) — broke when 5 Chrome windows landed on one desktop after a Chrome restart. New code AX-raises each fingerprintable window in turn and queries `frontWindowASId()` after each raise to build a complete `wid → fingerprint` map.

## Debug instrumentation (developer-only)

- **`AA_TRACE=<ns,ns,...>`** — enables namespaced tracing, npm-debug-style. Namespaces: `dump` (per-window state at every gesture step), `menu` (popup-menu probe). Unset/empty → near-noop. `AA_DEBUG=1` (set by `--debug`) is for human-readable logs only and does NOT activate trace.
- **Single `trace(label, wid: ?, pid: ?, wids: ?)` call site** bundles all diagnostics; no separate `dump`/`probeMenu` clutter at gesture steps.
- **`./src/helper menu-watch`** — interactive popup detector. Polls every 200 ms, prints on state change. Use to validate menu-detection heuristics without rerunning restore. Detection uses CG window list (layer > 0, owner-pid filtered, hard-coded blocklist of persistent overlays like Wispr Flow, Control Centre, Spotlight). AX-based menu detection is unreliable — context menus don't appear in AX trees.
- **`./src/helper bench <wid> <otherDesktop> <count>`** — ping-pong a single window between two desktops N times. Validates sequential-dispatch reliability and tunes sleep timings without disturbing the full layout.
- **`SLOW=<seconds>`** env var — adds N-second pauses at each drag step (mouse-down, post-drag, post-Ctrl+\<N\>) so the operator can screenshot. Use during `helper move` for visual debugging.

## Known unresolved issues / next steps

- **Wid pre-match is essential for iTerm2.** Title changes per shell command; no fingerprint matcher; wid is the only stable identifier for iTerm2 across the same session. Don't drop the wid pre-match in `executeRestoreLoop`.

## Resolved (auto-arange4 session)

- **Cross-monitor geometry restore.** `setAXWindowGeometry` now polls AX position via `waitForWindowOnScreen` (≤ 500 ms) when the target NSScreen differs from the current one, so `setSize` runs after the window settles on the target display instead of being clamped to the source. `nsScreenContainingAXPoint` (Displays.swift) uses a closest-screen fallback for boundary points like Chrome's `(-923, -2160)` which sits exactly on DELL's top edge under `NSPointInRect`'s half-open semantics. Verified live with a cross-display ping-pong on iTerm2 wid 255: laptop → DELL → laptop, both verifies ok within ±5 px. Same-display restores keep the original fast path (no extra waits). Test command added: `helper geom <wid> <x> <y> <w> <h>` exercises `axSetWindowGeometryByWid` in isolation. ARCHITECTURE.md updated.
- **Missing-window UI hint.** `finalizeDetails` (Restore.swift) classifies each unmatched entry as `app-not-running` (zero current CG windows for the app), `window-closed` (current count < saved count), or `no-match` (count is fine, matching itself failed — typically iTerm2 title volatility with no fingerprint matcher). The TS "Not found" list now renders `[closed]`, `[app not running]`, or `[no match]`.

## Context-window discipline (lessons from this session)

The previous session burned through context with avoidable verbosity. Going forward:

- **Capture restore output to files, grep-filter, then inspect.** A full `aa-restore --debug` stderr is ~50 lines × multiple runs = thousands of tokens if dumped raw. Use `2> /tmp/aa-r.stderr; grep '\[menu\]\|FAILED\|carried=' /tmp/aa-r.stderr` to extract just the relevant subset.
- **Avoid full file rewrites.** Each `Write` of a multi-hundred-line file dumps the whole content into the conversation. Use targeted `Edit` calls instead — only the changed strings appear in the result.
- **Diagnostic dumps gated behind `AA_TRACE`.** Don't enable them on every run; they multiply log volume. Run `AA_TRACE=dump,menu aa-restore --debug` only when actively diagnosing.
- **Use `helper bench` and `helper menu-watch` for tight iteration.** They run in seconds and don't require manual layout setup. Save full `aa-restore` for end-to-end verification.
- **SourceKit "Cannot find …" diagnostics after every Edit are noise** (no project file, each Swift file is parsed in isolation). Don't act on them; only act on real `swiftc` errors.

## External refs that informed this

- yabai source: <https://github.com/koekeishiya/yabai/blob/master/src/space_manager.c>
- Hammerspoon issue #3698 — `hs.spaces.moveWindowToSpace` doesn't work on Sequoia.
