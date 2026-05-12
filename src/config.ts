import { readFile, mkdir } from "fs/promises";
import { join } from "path";
import { homedir } from "os";

export const CONFIG_DIR = join(homedir(), ".auto-arrange");
export const CONFIG_PATH = join(CONFIG_DIR, "config.json");
export const LAYOUT_PATH = join(CONFIG_DIR, "layout.json");

type AppEntry = string | { name: string; titleRegex?: string };

interface RawConfig {
  apps: AppEntry[];
}

export interface Config {
  apps: string[];
  titleRegexes: Record<string, string>;
}

export async function ensureConfigDir(): Promise<void> {
  await mkdir(CONFIG_DIR, { recursive: true });
}

export async function loadConfig(): Promise<Config> {
  let raw: string;
  try {
    raw = await readFile(CONFIG_PATH, "utf-8");
  } catch {
    console.error(
      `Config not found at ${CONFIG_PATH}. Create it with a list of app names:`
    );
    console.error(`  { "apps": ["Google Chrome", "Slack"] }`);
    process.exit(1);
  }

  const parsed = JSON.parse(raw) as RawConfig;
  const apps: string[] = [];
  const titleRegexes: Record<string, string> = {};

  for (const entry of parsed.apps ?? []) {
    if (typeof entry === "string") {
      apps.push(entry);
    } else if (entry && typeof entry === "object" && entry.name) {
      apps.push(entry.name);
      if (entry.titleRegex) titleRegexes[entry.name] = entry.titleRegex;
    }
  }

  return { apps, titleRegexes };
}
