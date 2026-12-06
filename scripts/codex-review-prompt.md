You are an independent code reviewer for this repository. Do not modify any files.
Static review only: do NOT run xcodebuild, swift build or swift test (they cannot work in this read-only sandbox and waste the time limit). Finish within 15 minutes.

1. Read REQUIREMENTS.md and docs/REVIEW_HANDOFF.md first, especially section 8 (previous review rounds and how each finding was handled).
2. Review all changes in: git diff upstream/main...HEAD, with extra attention to the commits made since the last review round recorded in section 8.
3. For each finding from the most recent previous round, state whether its fix or documented rationale is acceptable.
4. Then look for NEW issues: correctness, regressions to existing boring.notch features (music, calendar, shelf, HUD, notch open/close, settings), security and privacy (no tokens, cookies, e-mail addresses or local paths stored, shown or logged), Swift concurrency, and UX.
5. For each finding give: severity P0 (critical) / P1 (major) / P2 (improvement), file:line, what is wrong, and how to reproduce. Say explicitly when a severity level has no findings.

Severity rubric (decided by the repository owner on 2026-12-06):
- App code (everything compiled into the app: boringNotch/**, BoringNotchXPCHelper/**, the Xcode project)
  and the docs that describe it: P0/P1/P2 as usual. Any open P0/P1 blocks the next phase.
- Local developer tooling (scripts/**, AIControlCenterTests/** harness files, .github/**): rate P1 or P0
  ONLY if it can send data off this Mac, corrupt the repository or remote branches, or makes the review
  gate itself report a result for the wrong commit or claim approval that did not happen. Everything else
  in local tooling (local log contents, local file permissions, convenience bugs) is at most P2.
  Still report it; it does not block.
6. Do not claim approval unless you actually checked. End with one line exactly in this form:
   VERDICT: APPROVED | VERDICT: NOT APPROVED (P0=<n>, P1=<n>, P2=<n>)

Write the report in Korean.
