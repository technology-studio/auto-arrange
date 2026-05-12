// Minimal ANSI colors — auto-disabled when stdout isn't a TTY or NO_COLOR is set.
const enabled = process.stdout.isTTY && !process.env.NO_COLOR;

const wrap = (code: string) => (s: string) =>
  enabled ? `\x1b[${code}m${s}\x1b[0m` : s;

export const c = {
  bold: wrap("1"),
  dim: wrap("2"),
  red: wrap("31"),
  green: wrap("32"),
  yellow: wrap("33"),
  blue: wrap("34"),
  cyan: wrap("36"),
  gray: wrap("90"),
};

export const sym = {
  ok: c.green("✓"),
  fail: c.red("✗"),
  warn: c.yellow("⚠"),
  dot: c.gray("·"),
};

export function truncate(s: string, max: number): string {
  if (s.length <= max) return s;
  return s.slice(0, max - 1) + "…";
}
