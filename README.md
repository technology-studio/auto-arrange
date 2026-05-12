# auto-arrange

macOS window layout save & restore across multiple spaces and monitors.

## Problem

When an external monitor is disconnected, macOS collapses all windows to the laptop screen. When reconnected, windows don't return to their original positions. This tool saves and restores window positions across all spaces.

## Requirements

- macOS (uses CoreGraphics + Accessibility APIs)
- [Bun](https://bun.sh/) runtime
- Xcode Command Line Tools (`xcode-select --install`) — for Swift compiler
- Accessibility permissions for Terminal/iTerm2 (System Settings > Privacy & Security > Accessibility)

## Setup

```bash
bun install
```

The Swift native helper compiles automatically on first run.

## Config

Edit `~/.auto-arrange/config.json` to whitelist which apps to track:

```json
{
  "apps": ["Google Chrome", "iTerm2", "Cursor"]
}
```

Run `bun run save` to see all visible app names — use the exact strings shown in the output.

### Stable title matching with `titleRegex`

Some apps put volatile content in the window title (e.g. Cursor renders `"<active-tab> — <workspace>"` — the active tab changes constantly). For these, replace the bare app name with an object containing a regex that captures only the stable portion:

```json
{
  "apps": [
    "Google Chrome",
    "iTerm2",
    { "name": "Cursor", "titleRegex": " — (.+)$" }
  ]
}
```

Capture group 1 of the first match is used as the matching key on both saved and current titles. If the regex doesn't match (or is invalid), the helper falls back to the full title. Save always stores raw titles, so you can change `titleRegex` without re-saving.

## Usage

```bash
bun run save      # Save current window layout (requires 2+ displays)
bun run restore   # Restore saved layout (requires matching display config)
```

### Save

- Only runs when 2+ displays are connected (safe for cron)
- Switches through spaces briefly to read positions, then returns
- Prints all visible windows — whitelisted ones are saved, others shown for reference
- Layout saved to `~/.auto-arrange/layout.json`

### Restore

- Checks that the same monitors are connected — exits if mismatch
- Switches to each space to restore window positions, then returns to original space
- Warns about windows that no longer exist (app was closed/restarted)

## Shell Aliases

Add to your `~/.zshrc` to run from anywhere:

```bash
alias aa-save="bun run --cwd /path/to/auto-arrange save"
alias aa-restore="bun run --cwd /path/to/auto-arrange restore"
```

Then reload: `source ~/.zshrc`

