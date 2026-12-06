#!/bin/bash
# Claude Code PostToolUse hook (async, asyncRewake) for Bash commands matching `git push*`.
# Reviews the commit that is actually on the remote: it only runs when the current branch's
# upstream ref equals HEAD after the command (so the commit is pushed), and passes that exact
# SHA to scripts/codex-review.sh. Exit 2 wakes Claude with the report; exit 0 = nothing to do.
set -uo pipefail
umask 077

INPUT=$(cat)
CMD=$(printf '%s' "$INPUT" | /usr/bin/python3 -I -c 'import json,sys; print(json.load(sys.stdin).get("tool_input",{}).get("command",""))' 2>/dev/null || true)
case "$CMD" in
    *"--dry-run"*|*" -n "*) exit 0 ;;   # nothing was pushed
    *"git push"*) ;;
    *) exit 0 ;;
esac

REPO="${CLAUDE_PROJECT_DIR:-$(cd "$(dirname "$0")/.." && pwd)}"
OUT_DIR="$HOME/Library/Logs/BoringNotchAI/reviews"
mkdir -p "$OUT_DIR" && chmod 700 "$OUT_DIR"

BRANCH=$(git -C "$REPO" symbolic-ref --quiet --short HEAD 2>/dev/null || echo "")
if [[ -z "$BRANCH" || "$BRANCH" == "main" ]]; then
    exit 0
fi
HEAD_SHA=$(git -C "$REPO" rev-parse HEAD 2>/dev/null || echo "")
UPSTREAM_SHA=$(git -C "$REPO" rev-parse --verify --quiet "@{upstream}" 2>/dev/null || echo "")
if [[ -z "$HEAD_SHA" || "$HEAD_SHA" != "$UPSTREAM_SHA" ]]; then
    exit 0   # the checked-out branch is not what is on the remote; do not review the wrong commit
fi
# Already reviewed this exact commit? Skip.
if ls "$OUT_DIR"/review-*-"${HEAD_SHA:0:7}".md >/dev/null 2>&1; then
    exit 0
fi

ERR="$OUT_DIR/hook-last-error.txt"
if REPORT=$("$REPO/scripts/codex-review.sh" "$HEAD_SHA" 2>"$ERR"); then
    {
        echo "[Codex auto-review finished for $BRANCH @ ${HEAD_SHA:0:7} (reviewed commit $HEAD_SHA)]"
        echo "Report file: ${REPORT/#$HOME/~}"
        echo "Verify each finding against the code before acting; record the round in docs/REVIEW_HANDOFF.md §8."
        echo "----- report -----"
        head -c 20000 "$REPORT"
    } >&2
    exit 2
else
    code=$?
    [[ $code -eq 3 ]] && exit 0   # another review already running
    {
        echo "[Codex auto-review FAILED for $BRANCH @ ${HEAD_SHA:0:7} (exit $code)]"
        head -c 2000 "$ERR" 2>/dev/null
    } >&2
    exit 2
fi
