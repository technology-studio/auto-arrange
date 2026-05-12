import { writeFile } from "fs/promises";
import { loadConfig, ensureConfigDir, LAYOUT_PATH } from "./config";
import { listAllWindows, type WindowInfo, type DisplayInfo } from "./native";
import { log as tlog } from "./timer";
import { c, sym, truncate } from "./ui";

export interface Layout {
  savedAt: string;
  displays: DisplayInfo[];
  windows: WindowInfo[];
}

export interface SaveOptions {
  filterWid?: number;
  debug?: boolean;
}

export async function save(opts: SaveOptions = {}): Promise<void> {
  const { filterWid, debug = false } = opts;
  const config = await loadConfig();
  await ensureConfigDir();

  if (debug) tlog("Calling native helper for list...");
  else console.log(c.dim("Scanning windows across all desktops..."));

  const data = await listAllWindows(config.apps, debug);

  if (data.displays.length < 2) {
    console.log(
      c.yellow(
        `${sym.warn} Skipping save: only ${data.displays.length} display(s) connected — external monitor must be present.`
      )
    );
    return;
  }

  const whitelisted = new Set(config.apps);
  const byApp = new Map<string, WindowInfo[]>();
  for (const w of data.windows) {
    const list = byApp.get(w.app) || [];
    list.push(w);
    byApp.set(w.app, list);
  }

  // Filter to whitelisted apps (and optionally a single wid)
  let saved = data.windows.filter((w) => whitelisted.has(w.app));
  if (filterWid !== undefined) {
    saved = saved.filter((w) => w.windowId === filterWid);
  }

  if (saved.length === 0) {
    console.log(c.yellow(`${sym.warn} No whitelisted windows found.`));
    console.log(c.dim(`   Whitelist: ${config.apps.join(", ")}`));
    return;
  }

  const layout: Layout = {
    savedAt: new Date().toISOString(),
    displays: data.displays,
    windows: saved,
  };

  await writeFile(LAYOUT_PATH, JSON.stringify(layout, null, 2) + "\n");

  // Summary
  const appCount = new Set(saved.map((w) => w.app)).size;
  const spaceCount = new Set(
    saved.filter((w) => !w.isAllSpaces).map((w) => w.desktopIndex)
  ).size;

  console.log();
  console.log(
    c.bold(
      `Saved ${c.cyan(String(saved.length))} window(s) across ${c.cyan(
        String(spaceCount)
      )} desktop(s) from ${c.cyan(String(appCount))} app(s).`
    )
  );
  console.log();

  // Per-app breakdown
  const whitelistedApps = [...byApp.entries()]
    .filter(([app]) => whitelisted.has(app))
    .sort((a, b) => a[0].localeCompare(b[0]));
  const skippedApps = [...byApp.entries()]
    .filter(([app]) => !whitelisted.has(app))
    .map(([app]) => app)
    .sort();

  for (const [app, wins] of whitelistedApps) {
    const inScope = wins.filter((w) =>
      filterWid !== undefined ? w.windowId === filterWid : true
    );
    if (inScope.length === 0) continue;
    console.log(`  ${sym.ok} ${c.bold(app)} ${c.gray(`(${inScope.length})`)}`);
    if (debug) {
      for (const w of inScope) {
        const loc = w.isAllSpaces ? "all desktops" : `desktop #${w.desktopIndex}`;
        console.log(
          `    ${c.gray("·")} ${c.dim(truncate(w.title || "(untitled)", 60))} ${c.gray(
            `— ${loc}, pos=[${w.position}], size=[${w.size}]`
          )}`
        );
      }
    }
  }

  if (skippedApps.length > 0) {
    console.log();
    console.log(
      c.dim(`Skipped (not in whitelist): ${skippedApps.join(", ")}`)
    );
  }

  console.log();
  console.log(c.dim(`Layout: ${LAYOUT_PATH}`));
}
