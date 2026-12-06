#!/bin/bash
# Run an independent, read-only Codex review of ONE commit against upstream/main.
#
#   scripts/codex-review.sh [<commit>]     # default: HEAD, resolved once at start
#
# - The commit is checked out into a temporary detached worktree, so later edits or commits in
#   the main checkout cannot change what is reviewed.
# - Reviews run one at a time. A second request WAITS for the running one (up to 25 minutes)
#   instead of being dropped.
# - A report counts as complete only if Codex exited 0 and the report ends with a VERDICT line.
#   Incomplete output is kept as *.incomplete.md and never becomes latest.md.
# - Codex's own console output is saved through scripts/redact.pl.
#
# Exit: 0 complete (prints report path) | 3 could not get the lock in time | 4 incomplete/failed
set -euo pipefail
umask 077

REPO="$(cd "$(dirname "$0")/.." && pwd)"
OUT_DIR="$HOME/Library/Logs/BoringNotchAI/reviews"
LOCK="$OUT_DIR/.lock"
mkdir -p "$OUT_DIR"
chmod 700 "$OUT_DIR"

SHA=$(git -C "$REPO" rev-parse --verify "${1:-HEAD}^{commit}")
SHORT=${SHA:0:7}

# --- one review at a time; wait instead of dropping -------------------------------------------
acquire_lock() {
    local waited=0
    while ! mkdir "$LOCK" 2>/dev/null; do
        # Stale lock (holder died)? Remove it.
        local holder
        holder=$(cat "$LOCK/pid" 2>/dev/null || echo "")
        if [[ -n "$holder" ]] && ! kill -0 "$holder" 2>/dev/null; then
            rm -rf "$LOCK"
            continue
        fi
        if (( waited >= 1500 )); then
            return 1
        fi
        sleep 10
        waited=$((waited + 10))
    done
    echo $$ > "$LOCK/pid"
}
if ! acquire_lock; then
    echo "Timed out waiting for the running Codex review; $SHORT was not reviewed." >&2
    exit 3
fi

WORKTREE=""
cleanup() {
    if [[ -n "$WORKTREE" ]]; then
        git -C "$REPO" worktree remove --force "$WORKTREE" >/dev/null 2>&1 || true
    fi
    rm -rf "$LOCK"
}
trap cleanup EXIT

git -C "$REPO" fetch --quiet upstream 2>/dev/null || true
WORKTREE=$(mktemp -d "${TMPDIR:-/tmp}/codex-review-$SHORT-XXXXXX")
git -C "$REPO" worktree add --quiet --detach "$WORKTREE" "$SHA"

STAMP=$(date +%Y%m%d-%H%M%S)
REPORT="$OUT_DIR/review-$STAMP-$SHORT.md"
RUNLOG="$OUT_DIR/review-$STAMP-$SHORT.log"
set +e
{
    cat "$REPO/scripts/codex-review-prompt.md"
    echo
    echo "Commit under review: $SHA (HEAD of this worktree). Review exactly this commit."
} | codex exec -s read-only -C "$WORKTREE" -o "$REPORT" - 2>&1 | "$REPO/scripts/redact.pl" > "$RUNLOG"
CODEX_STATUS=${PIPESTATUS[1]}
set -e

VERDICT=$(grep -E '^[[:space:]]*VERDICT: (APPROVED|NOT APPROVED)' "$REPORT" 2>/dev/null | tail -1 || true)
if [[ "$CODEX_STATUS" -ne 0 || -z "$VERDICT" ]]; then
    if [[ -s "$REPORT" ]]; then
        mv "$REPORT" "${REPORT%.md}.incomplete.md"
    fi
    echo "Codex review of $SHORT is incomplete (codex exit $CODEX_STATUS, verdict line: ${VERDICT:-missing})." >&2
    echo "Diagnostic log (redacted): ~/Library/Logs/BoringNotchAI/reviews/$(basename "$RUNLOG")" >&2
    exit 4
fi

# Record the reviewed commit inside the report itself.
{ echo "<!-- reviewed-commit: $SHA -->"; cat "$REPORT"; } > "$REPORT.tmp" && mv "$REPORT.tmp" "$REPORT"
ln -sf "$REPORT" "$OUT_DIR/latest.md"
echo "$REPORT"
