import { readFile } from "fs/promises";
import { LAYOUT_PATH, loadConfig } from "./config";
import { getDisplays, restoreWindows, type DisplayInfo } from "./native";
import type { Layout } from "./save";
import { log as tlog } from "./timer";
import { c, sym, truncate } from "./ui";

export interface RestoreOptions {
  filterWid?: number;
  debug?: boolean;
}

interface MatchDetail {
  app: string;
  title: string;
  matchedBy: "wid" | "title" | "fingerprint" | "none";
  desktop?: number;
  newWid?: number;
  missingReason?: "app-not-running" | "window-closed" | "no-match";
}

interface RestoreResult {
  restored: number;
  warned: number;
  missing: number;
  details: MatchDetail[];
}

function displaysMatch(
  saved: DisplayInfo[],
  current: DisplayInfo[]
): string | null {
  const savedNames = saved.map((d) => d.name).sort();
  const currentNames = current.map((d) => d.name).sort();

  if (savedNames.length !== currentNames.length) {
    return (
      `Display count mismatch: layout saved with ${savedNames.length} display(s) [${savedNames.join(", ")}], ` +
      `but ${currentNames.length} connected [${currentNames.join(", ")}]`
    );
  }
  for (let i = 0; i < savedNames.length; i++) {
    if (savedNames[i] !== currentNames[i]) {
      return `Display mismatch: saved [${savedNames.join(", ")}] vs current [${currentNames.join(", ")}]`;
    }
  }
  return null;
}

function formatAge(savedAt: string): string {
  const delta = Date.now() - new Date(savedAt).getTime();
  const minutes = Math.floor(delta / 60_000);
  if (minutes < 60) return `${minutes}m ago`;
  const hours = Math.floor(minutes / 60);
  if (hours < 24) return `${hours}h ago`;
  const days = Math.floor(hours / 24);
  return `${days}d ago`;
}

export async function restore(opts: RestoreOptions = {}): Promise<void> {
  const { filterWid, debug = false } = opts;
  const started = performance.now();

  let raw: string;
  try {
    raw = await readFile(LAYOUT_PATH, "utf-8");
  } catch {
    console.error(c.red(`${sym.fail} No saved layout at ${LAYOUT_PATH}`));
    console.error(c.dim("Run `aa-save` first."));
    process.exit(1);
  }

  const layout: Layout = JSON.parse(raw);

  // Check display configuration
  if (debug) tlog("Checking displays...");
  const currentDisplays = await getDisplays();
  const mismatch = displaysMatch(layout.displays, currentDisplays);
  if (mismatch) {
    console.error(c.red(`${sym.fail} ${mismatch}`));
    process.exit(1);
  }

  const spaceCount = new Set(
    layout.windows.filter((w) => !w.isAllSpaces).map((w) => w.desktopIndex)
  ).size;

  console.log(
    c.bold(
      `Restoring ${c.cyan(String(layout.windows.length))} window(s) across ${c.cyan(String(spaceCount))} desktop(s)`
    ) + c.dim(` (saved ${formatAge(layout.savedAt)})`)
  );
  console.log(c.dim(`Displays OK: ${currentDisplays.map((d) => d.name).join(", ")}`));
  console.log();

  let windows = layout.windows;

  if (filterWid !== undefined) {
    windows = windows.filter((w) => w.windowId === filterWid);
    if (windows.length === 0) {
      console.error(c.red(`${sym.fail} No window with wid=${filterWid} in saved layout.`));
      process.exit(1);
    }
    console.log(c.dim(`(filtered to wid=${filterWid})`));
  }

  if (debug) tlog("Calling native helper for restore...");
  const config = await loadConfig();
  const result = (await restoreWindows(windows, config.titleRegexes, debug)) as RestoreResult;

  // Human-readable per-window breakdown
  const sorted = [...result.details].sort((a, b) => {
    if (a.app !== b.app) return a.app.localeCompare(b.app);
    return (a.desktop ?? 0) - (b.desktop ?? 0);
  });

  const matched = sorted.filter((d) => d.matchedBy !== "none");
  const missing = sorted.filter((d) => d.matchedBy === "none");

  if (matched.length > 0) {
    console.log(c.bold("Matched:"));
    for (const d of matched) {
      const how =
        d.matchedBy === "wid"
          ? c.gray("[wid]")
          : d.matchedBy === "title"
          ? c.gray("[title]")
          : d.matchedBy === "fingerprint"
          ? c.cyan("[fingerprint]")
          : "";
      const desktop = d.desktop ? c.dim(`→ Desktop ${d.desktop}`) : "";
      console.log(
        `  ${sym.ok} ${c.bold(d.app)} ${c.dim(truncate(d.title || "(untitled)", 60))} ${desktop} ${how}`
      );
    }
  }

  if (missing.length > 0) {
    console.log();
    console.log(c.bold(c.yellow("Not found:")));
    for (const d of missing) {
      const hint =
        d.missingReason === "window-closed"
          ? c.gray("[closed]")
          : d.missingReason === "app-not-running"
          ? c.gray("[app not running]")
          : c.gray("[no match]");
      console.log(
        `  ${sym.fail} ${c.bold(d.app)} ${c.dim(truncate(d.title || "(untitled)", 60))} ${hint}`
      );
    }
  }

  // Summary
  const elapsed = ((performance.now() - started) / 1000).toFixed(1);
  console.log();
  const summary = [
    `${sym.ok} ${result.restored} restored`,
    result.warned > 0 ? `${sym.warn} ${result.warned} failed` : null,
    result.missing > 0 ? `${sym.fail} ${result.missing} missing` : null,
  ]
    .filter(Boolean)
    .join(c.dim("  ·  "));
  console.log(`${summary} ${c.dim(`(${elapsed}s)`)}`);
}
