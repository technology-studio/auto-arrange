# Auto-Arrange: macOS Window Layout Save & Restore

## Problem

On a MacBook with an external monitor extending the desktop (positioned above), when the external monitor is disconnected, macOS moves all windows to the laptop's built-in display. When the monitor is reconnected, macOS does **not** restore windows to their previous positions. The user must manually rearrange windows every time.

## User's Setup

- **Primary display**: MacBook built-in (Color LCD, 3456x2234 Retina)
- **Secondary display**: DELL U2718Q (3840x2160 4K), positioned **above** the laptop
- **macOS setting**: "Displays have separate Spaces" is **disabled** — all monitors share one continuous desktop space
- Coordinate system: windows on the external (top) monitor have **negative Y** values (e.g., `y = -2160`)

## Goal

A lightweight TypeScript CLI tool with two subcommands:

1. **`save`** — Snapshot positions of whitelisted app windows and persist to disk. Also prints all visible windows (including non-whitelisted) so the user can see what app names to add to config.
2. **`restore`** — Read the saved snapshot, verify monitor configuration matches, and move each window back to its saved position and size.

## Decisions

| # | Topic | Decision |
|---|-------|----------|
| 1 | CLI framework | **yargs** |
| 2 | Storage location | `~/.auto-arrange/layout.json` |
| 3 | Profiles | **Single** save/restore (overwrite) |
| 4 | Window matching | **By app name** — whitelisted apps only, configured in `~/.auto-arrange/config.json` |
| 5 | Missing windows on restore | **Warn** and skip |
| 6 | New/unknown windows | Print to console so user knows what string to add to config |
| 7 | Monitor detection | **Check** monitor config before restore — if mismatch, print problem and **quit** |
| 8 | Scope | **Whitelisted apps only** from config |
| 9 | Runtime | **Bun** — run TypeScript directly, no transpilation |
| 10 | Permissions | No special handling — user manages Accessibility permissions themselves |

## Technical Approach

- **Language**: TypeScript
- **Runtime**: Bun (runs .ts directly)
- **CLI framework**: yargs
- **Window management**: macOS JXA (JavaScript for Automation) invoked via `osascript`
- **Config**: `~/.auto-arrange/config.json` — whitelist of app names
- **Layout storage**: `~/.auto-arrange/layout.json` — saved window positions

### Config file (`~/.auto-arrange/config.json`)

```json
{
  "apps": ["Google Chrome", "Slack", "iTerm2"]
}
```

### Layout file (`~/.auto-arrange/layout.json`)

```json
{
  "savedAt": "2026-04-07T10:00:00Z",
  "displays": [
    { "name": "Color LCD", "width": 3456, "height": 2234 },
    { "name": "DELL U2718Q", "width": 3840, "height": 2160 }
  ],
  "windows": [
    {
      "app": "Google Chrome",
      "index": 0,
      "title": "...",
      "position": [-923, -2160],
      "size": [3840, 2050]
    }
  ]
}
```

### CLI Usage

```bash
bun run src/index.ts save      # Save current layout
bun run src/index.ts restore   # Restore saved layout
```

### Behavior

#### `save`
1. Read config to get whitelisted app names
2. Query all visible windows via JXA
3. Print **all** visible windows to console (so user can see app name strings for config)
4. Filter to whitelisted apps only
5. Capture current display configuration
6. Write layout.json

#### `restore`
1. Read config and layout.json
2. Query current display configuration
3. **Compare** displays to saved — if mismatch (fewer monitors, different monitors), print the problem and exit
4. For each saved window, find the matching app's windows (by app name, matched by index order)
5. Set position and size via JXA
6. Warn about any saved windows that couldn't be found
