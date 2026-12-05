# AI Control Center fixtures

All files here are **synthetic**. They follow the shape of the public sample in
CodexBar `docs/cli.md` (checked 2026-12-05) and were NOT captured from a real account.
They contain no e-mail addresses, account ids, paths or tokens.

Undocumented shapes (marked `unverified-*`) are guesses used only to exercise defensive
parsing. Replace/extend with sanitized real output in Phase 2.

## `cb085_*` (CodexBar 0.85.0, observed 2026-12-05)

Structure copied from real `CodexBarCLI usage --provider <id> --format json --json-only` output of
CodexBar 0.85.0 (build 178). All values (percentages, dates, plan, ids, e-mail, credit entries) were
replaced with synthetic ones; no real output is committed. Observations:

- Top level is always an **array**, even for a single provider.
- Errors: `{"kind": "provider"|"args", "code": 1, "message": "…"}` with process exit code 1.
  An argument error reports `"provider": "cli"`.
- `rateWindowLabels` maps `primary`/`secondary` to display labels.
- Antigravity adds `usage.extraRateWindows[] = {title, window{usedPercent, windowMinutes, resetsAt}, id}`.
- Extra keys seen: `resetDescription`, `dataConfidence` (`exact` / `percentOnly`), `planObservation`,
  `codexResetCredits`, `providerCost`. The top-level `version` was the Codex CLI version, not CodexBar's.
- `--provider` takes a single id (or `all`/`both`); a comma list is rejected.
