import { $, Glob } from "bun";
import { join } from "path";
import { access, constants } from "fs/promises";

const NATIVE_DIR = join(import.meta.dir, "native");
const HELPER_BIN = join(import.meta.dir, "helper");

export interface WindowInfo {
  app: string;
  windowId: number;
  title: string;
  position: [number, number];
  size: [number, number];
  desktopIndex: number;   // 1-based user-visible Mission Control desktop number
  fingerprint?: string;   // legacy single signature; first entry of fingerprints
  fingerprints?: string[]; // app-specific stable signatures (e.g. Chrome URLs), best first
  isAllSpaces: boolean;
}

export interface DisplayInfo {
  name: string;
  width: number;
  height: number;
}

export interface ListOutput {
  displays: DisplayInfo[];
  windows: WindowInfo[];
}

export interface RestoreResult {
  restored: number;
  warned: number;
  missing: number;
}

async function listSwiftSources(): Promise<string[]> {
  const glob = new Glob("**/*.swift");
  const files: string[] = [];
  for await (const f of glob.scan({ cwd: NATIVE_DIR, absolute: true })) {
    files.push(f);
  }
  return files.sort();
}

async function ensureHelper(): Promise<string> {
  try {
    await access(HELPER_BIN, constants.X_OK);
    const sources = await listSwiftSources();
    const binMtime = (await Bun.file(HELPER_BIN).lastModified) ?? 0;
    let stale = false;
    for (const s of sources) {
      const m = (await Bun.file(s).lastModified) ?? 0;
      if (m > binMtime) { stale = true; break; }
    }
    if (stale) await compile();
  } catch {
    await compile();
  }
  return HELPER_BIN;
}

async function compile(): Promise<void> {
  console.log("Compiling native helper...");
  const sources = await listSwiftSources();
  await $`swiftc -O -o ${HELPER_BIN} ${sources} -framework Cocoa -framework ApplicationServices`.quiet();
}

export async function listAllWindows(
  appFilter: string[] = [],
  debug: boolean = false
): Promise<ListOutput> {
  const bin = await ensureHelper();
  const proc = Bun.spawn([bin, "list", ...appFilter], {
    stdin: "ignore",
    stdout: "pipe",
    stderr: debug ? "inherit" : "ignore",
    env: { ...process.env, AA_DEBUG: debug ? "1" : "0" },
  });
  const output = await new Response(proc.stdout).text();
  await proc.exited;
  return JSON.parse(output) as ListOutput;
}

export async function getDisplays(): Promise<DisplayInfo[]> {
  const raw = await $`system_profiler SPDisplaysDataType -json`.text();
  const data = JSON.parse(raw);
  const displays: DisplayInfo[] = [];
  for (const gpu of data.SPDisplaysDataType ?? []) {
    for (const d of gpu.spdisplays_ndrvs ?? []) {
      const name = d._name ?? "Unknown";
      const res = d._spdisplays_resolution ?? d.spdisplays_resolution ?? "";
      const match = res.match(/(\d+)\s*x\s*(\d+)/);
      displays.push({
        name,
        width: match ? parseInt(match[1]) : 0,
        height: match ? parseInt(match[2]) : 0,
      });
    }
  }
  return displays;
}

export async function restoreWindows(
  windows: WindowInfo[],
  titleRegexes: Record<string, string> = {},
  debug: boolean = false
): Promise<RestoreResult> {
  const bin = await ensureHelper();
  const input = JSON.stringify({ windows, titleRegexes });
  const proc = Bun.spawn([bin, "restore"], {
    stdin: "pipe",
    stdout: "pipe",
    stderr: debug ? "inherit" : "ignore",
    env: { ...process.env, AA_DEBUG: debug ? "1" : "0" },
  });
  proc.stdin.write(input);
  proc.stdin.end();
  const output = await new Response(proc.stdout).text();
  await proc.exited;
  return JSON.parse(output) as RestoreResult;
}
