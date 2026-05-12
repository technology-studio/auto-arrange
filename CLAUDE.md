# auto-arrange

See [ARCHITECTURE.md](./ARCHITECTURE.md) for the layout and non-obvious patterns. Read the code for details.

## Architecture & code

- **Update ARCHITECTURE.md whenever a change invalidates it** (file moves, new top-level dirs, changes to AppMatcher contract, new non-obvious pattern). Do it in the same change, not later.
- New app support → one file in `src/native/Matchers/` + one entry in `AppMatcherRegistry`. Don't add app-specific branches to `Commands/`.

## Testing

- Test in smallest scope: `aa-save -- --wid N`, `src/helper move <wid> <desktop>`, `src/helper geom <wid> <x> <y> <w> <h>`. Don't run full restore to validate small changes.
- **Redirect test output, then grep — never dump full stderr into context.** The output structure is well known: `aa-restore --debug` produces ~50 lines/run; `helper bench` produces 1 line/iteration; `helper geom` produces a single `ok|failed`. Pipe to `/tmp/aa-*.log` and `grep` for the specific signals you need:
  - `aa-restore`: `grep '\[match\]\|\[dispatch\] FAILED\|carried=\|FAILED\|missing\|restored'`
  - `helper bench`: `grep 'OK\|FAIL\|done'`
  - `helper move`: trailing `ok|failed` line
  - SourceKit "Cannot find …" after every Swift edit are noise (each file parsed in isolation, no project file). Ignore unless `swiftc` itself errors.
- Bun's compile step uses `.quiet()` (`src/native.ts`), so any swiftc warnings are suppressed in the dev workflow. Run `swiftc -O <sources> -framework Cocoa -framework ApplicationServices` directly to surface them.

## Commits

- Use [Conventional Commits](https://www.conventionalcommits.org/): `<type>(<scope>)?: <subject>`.
- Types: `feat`, `fix`, `refactor`, `perf`, `docs`, `test`, `chore`, `build`, `ci`, `style`, `revert`.
- Subject in imperative mood, lowercase, no trailing period, ≤72 chars.
- Breaking changes: append `!` after type/scope (e.g. `feat(matcher)!: …`) and add a `BREAKING CHANGE:` footer.
- One logical change per commit. Don't bundle unrelated fixes.
