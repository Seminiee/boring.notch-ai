#!/bin/bash
# Claude Code PostToolUse hook (async, asyncRewake): after a successful `git push` of a
# non-main branch, run scripts/codex-review.sh and wake Claude with the report.
# Exit 2 = wake Claude (report on stderr). Exit 0 = nothing to do.
set -uo pipefail

INPUT=$(cat)
CMD=$(printf '%s' "$INPUT" | /usr/bin/python3 -I -c 'import json,sys; print(json.load(sys.stdin).get("tool_input",{}).get("command",""))' 2>/dev/null || true)
case "$CMD" in
    *"--dry-run"*|*" -n "*) exit 0 ;;   # nothing was pushed
    *"git push"*) ;;
    *) exit 0 ;;
esac

REPO="${CLAUDE_PROJECT_DIR:-$(cd "$(dirname "$0")/.." && pwd)}"
BRANCH=$(git -C "$REPO" rev-parse --abbrev-ref HEAD 2>/dev/null || echo "")
if [[ -z "$BRANCH" || "$BRANCH" == "main" || "$BRANCH" == "HEAD" ]]; then
    exit 0
fi

if REPORT=$("$REPO/scripts/codex-review.sh" 2>/tmp/codex-review-hook.err); then
    {
        echo "[Codex auto-review finished for $BRANCH @ $(git -C "$REPO" rev-parse --short HEAD)]"
        echo "Report file: $REPORT"
        echo "Verify each finding against the code before acting; record the round in docs/REVIEW_HANDOFF.md §8."
        echo "----- report -----"
        head -c 20000 "$REPORT"
    } >&2
    exit 2
else
    code=$?
    [[ $code -eq 3 ]] && exit 0   # another review already running
    {
        echo "[Codex auto-review FAILED for $BRANCH (exit $code)]"
        cat /tmp/codex-review-hook.err 2>/dev/null | head -c 2000
    } >&2
    exit 2
fi
