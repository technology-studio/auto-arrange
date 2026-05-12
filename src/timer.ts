const start = performance.now();

export function ts(): string {
  const elapsed = (performance.now() - start) / 1000;
  return elapsed.toFixed(3).padStart(6, "0");
}

export function log(msg: string): void {
  console.log(`  [${ts()}] ${msg}`);
}
