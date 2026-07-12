# Architecture

Bun + TS CLI driving a Swift helper binary for macOS APIs (CGS, AX, private SkyLight). macOS 15.x Sequoia, SIP enabled.

## Layout

```
src/
  *.ts                        CLI (yargs) + save/restore wrappers
  native.ts                   Bun↔Swift bridge; globs and compiles src/native/**/*.swift
  helper                      compiled binary
  native/
    main.swift                arg dispatch
    Core/                     framework-level helpers (Logging, CGSAPI, Spaces, Displays, AXWindows)
    Matchers/                 AppMatcher protocol + registry; one file per app (ChromeMatcher)
    Commands/                 List (save), Restore, Move, Debug — app-agnostic
~/.auto-arrange/
  config.json                 { apps: [...] } whitelist
  layout.json                 snapshot
```

## Adding an app

One file in `Matchers/` implementing `AppMatcher`, one entry in `AppMatcherRegistry.matchers`. No `Commands/` changes.

`AppMatcher` purpose by method:
- `computeFingerprints()` — global pre-pass; produces `[asId: [candidate-fingerprints]]`, ordered most-stable first; each candidate must be unique to its window at computation time (Chrome: unique tab URLs in tab-strip order).
- `frontWindowASId()` — used by **save** after each Ctrl+N to identify the AS-window now visible.
- `widByASId()` — used by **restore** when all the app's windows are typically on one desktop (post-restart) — pairs by AX/AS index.
- `normalizeAXTitle(_:)` — strip per-app suffix.

## Non-obvious patterns

- **`desktopIndex` (1-based MC number) is the source of truth.** `ManagedSpaceID` is not stable across add/remove desktops. Don't persist spaceIds.
- **AS↔CG order pairing breaks across desktops** — Chrome's `chrome.windows()` Z-order ≠ CG enumeration order once windows span spaces. Both save and restore use a Ctrl+N **mapping pass**: visit each desktop and AX-raise each matcher-app window in turn (`resolveFingerprintsByRaising`, shared in `Matchers/AppMatcher.swift`), so `frontWindowASId()` identifies it — desktops holding several windows of the same app get every window fingerprinted. Windows AX exposes from *other* spaces (fullscreen) are skipped: raising them would switch space mid-pass.
- **Save uses Ctrl+N (real switch) for discovery. Restore uses Ctrl+N for discovery, then CGS for the geometry pass + `fixCompositor()` at end.** CGS is silent but desyncs the compositor; Ctrl+N is animated but stays in sync. Don't mix without thinking.
- **AX is space-filtered.** `kAXWindowsAttribute` for an app returns only windows on the current desktop (+ all-spaces). Both save and restore deal with this by cycling Ctrl+N through every desktop the layout references and aggregating AX results. (The previous restore design assumed a Chrome/Cursor restart had collapsed all windows onto the current desktop; that assumption is gone — restore now works regardless of where windows currently live.)
- **`AppMatcher.widByASId()` is unused on restore** post-aggregation. Kept on the protocol for completeness; the per-desktop pairing built during the discovery cycle is what restore uses for fingerprint resolution.
- **CG coords are space-offset; AX coords are screen-relative.** Don't mix. Layout stores AX.
- **`setAXWindowGeometry` order matters**: position → size → position. First position avoids size-clamp; second position recovers from size-set shift.
- **Cross-display geometry restore needs an explicit settle wait.** When the saved position is on a different `NSScreen` than the window's current position, the first `setPosition` teleports the window across but the window manager processes the move asynchronously — calling `setSize` before that completes lets macOS clamp the size to the *source* display's bounds (e.g., a saved DELL `[2056, 1200]` becomes laptop-clamped, drifting `~885 px` wider once re-positioned). `setAXWindowGeometry` polls AX position via `waitForWindowOnScreen` until the window's top-left lands on the target screen (≤ 500 ms) before sizing. Display lookup uses `nsScreenContainingAXPoint` (Displays.swift) with a closest-screen fallback for boundary points like Chrome's `(-923, -2160)` which sits exactly on DELL's top edge under `NSPointInRect`'s half-open semantics. Same-display restores skip the wait.
- **Cross-space move (`moveWindowViaDesktopShortcut`) requires Ctrl+\<N\>**, not Ctrl+Right — synthetic Ctrl+Right switches space but the held window stays behind.
- **Activate the owning app before synthetic clicks.** Otherwise iTerm (running the tool) is topmost and the click goes to it.
- **Required user setup**: Accessibility for the helper binary, "Switch to Desktop 1..N" shortcuts enabled (Ctrl+\<N\>), Automation permission for Chrome, "Displays have separate Spaces" off.
- **Per-app `titleRegex` in config** stabilizes title-based matching when the AX title contains volatile parts (e.g. Cursor's `"<active-tab> — <workspace>"` — only the workspace is stable). Capture group 1 of the first match becomes the lookup key on both saved and current titles; bad/no match falls back to the full title. Save still stores raw titles, so changing the regex never requires a re-save. Applied in `Restore.swift`'s `stableTitleKey`; threaded from `Config.titleRegexes` via the restore stdin payload.
- **Restore matching priority:** wid (instant, alive-CG) → title regex → fingerprint (per-window, via `resolveFingerprintsByRaising`). Wid pre-match is essential for iTerm2 (titles change every shell command, no fingerprint matcher). Don't drop it.
- **Fingerprint matching is membership-based, not equality-based.** Save stores up to 3 candidates per window (`fingerprints`, first-in-tab-order = most stable) plus the legacy single `fingerprint` field (= first candidate) so older builds can read new layouts; restore matches an entry to a window when *any* saved candidate appears among the window's current candidates. This survives selection shift (the saved tab must still be open and unique, not be the picker's first choice again). Old layouts with only `fingerprint` parse as a one-element list — no re-save needed.
- **Per-desktop dispatch flow** (in `processDesktop`): visit desktop → match remaining entries against `axHere` → for each window-to-dispatch: place target at known position (0, 44), stash all siblings at (1500, 100), call `dispatchOneWindow` (which delegates to `dragHeldWindowToDesktop`), then return to source. Stash-except-target ensures the click can't land on a stacked sibling; placing target at (0, 44) ensures click coords are deterministic regardless of where the window happened to be (incl. leftover stash positions from prior runs).
- **Drag-and-carry click coord: `pos.x + 80, pos.y + 12`.** Lands in the gap between traffic-light buttons (x ≤ ~70) and the first Chrome tab (x > ~80, y > ~4). y+2 is the resize handle. Single 1-px drag is what makes macOS classify the gesture as a window-carry; bigger drags get re-classified as cursor moves or tab-drags. Pinned timing in `dragHeldWindowToDesktop`: 150 ms post-drag, 400 ms post-Ctrl+\<N\>. Other sleeps tested down to 0 with annotated baselines for recovery.
- **Sequential dispatches MUST clear Ctrl modifier before the next mouse-down.** A previous Ctrl+\<N\> keystroke leaves Ctrl logically held; the next mouseDown becomes Ctrl+click → Chrome opens a context menu → carry aborts. `dragHeldWindowToDesktop` sends an explicit Ctrl keyUp at the start of every gesture. Removing this re-introduces the "first dispatch works, all subsequent ones fail with a context menu" bug.
- **Popup detection uses CG window list, not AX.** Context menus don't appear in AX trees (verified empirically). Detection: layer > 0, owner-pid filtered, blocklist of persistent overlays (Wispr Flow, Control Centre, etc.). Implemented in `isContextMenuVisible`. Used by the gated `probeMenu` / `trace` instrumentation.
- **Debug instrumentation is namespaced.** `AA_TRACE=dump,menu` enables developer-only dumps; default `--debug` (AA_DEBUG=1) only emits human-readable logs. Single `trace(label, wid:, pid:, wids:)` call site in `Logging.swift` bundles every diagnostic at a gesture step. When namespace is unset, calls are near-noop (one Set lookup).
- **Helper subcommands for tight iteration:** `helper bench <wid> <other> <count>` ping-pongs a single window for sleep-tuning; `helper menu-watch` interactively detects popups; `helper move <wid> <desktop>` does one move standalone. Use these instead of full `aa-restore` to validate primitive changes.
