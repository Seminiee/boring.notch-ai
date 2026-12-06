#!/bin/bash
# Run an independent, read-only Codex review of ONE commit against upstream/main.
#
#   scripts/codex-review.sh [<commit>]     # default: HEAD, resolved once at start
#   scripts/codex-review.sh --check <report.md>   # exit 0 iff the file is a complete report
#
# Invariants
# - The reviewed commit is fixed at start and checked out into a temporary detached worktree,
#   so edits or commits in the main checkout cannot change what is reviewed.
# - One review at a time. A second request WAITS (up to 25 min) instead of being dropped.
#   A lock whose owner is gone (dead pid, or no pid after 2 min) is cleared.
# - Nothing Codex writes is stored or forwarded raw: the report is written to a private temp
#   dir, repository paths are made relative, and it passes scripts/redact.pl before it is saved.
#   Codex's console output goes through the same filter.
# - A report is COMPLETE only if codex exited 0 and its last non-empty line is exactly
#   "VERDICT: APPROVED" or "VERDICT: NOT APPROVED (P0=<n>, P1=<n>, P2=<n>)".
#   Anything else is kept as *.incomplete.md, never becomes latest.md, and never counts as
#   "already reviewed".
#
# Exit: 0 complete (prints report path) | 3 lock wait timed out | 4 incomplete/failed
set -euo pipefail
umask 077

REPO="$(cd "$(dirname "$0")/.." && pwd)"
OUT_DIR="$HOME/Library/Logs/BoringNotchAI/reviews"
LOCK="$OUT_DIR/.lock"
REDACT="$REPO/scripts/redact.pl"
VERDICT_RE='^VERDICT: (APPROVED|NOT APPROVED \(P0=[0-9]+, P1=[0-9]+, P2=[0-9]+\))$'

is_complete_report() {
    local last
    last=$(grep -v -E '^[[:space:]]*$' "$1" 2>/dev/null | tail -1 || true)
    [[ "$last" =~ $VERDICT_RE ]]
}

if [[ "${1:-}" == "--check" ]]; then
    # A saved COMPLETE report: not *.incomplete.md, first line is the reviewed-commit marker
    # written only on success, and the last non-empty line is a valid VERDICT.
    f="${2:?report path}"
    want="${3:-}"   # optional full SHA the report must be for
    [[ "$f" != *.incomplete.md ]] || exit 1
    head -1 "$f" 2>/dev/null | grep -q -E '^<!-- reviewed-commit: [0-9a-f]{40} -->$' || exit 1
    if [[ -n "$want" ]]; then
        head -1 "$f" | grep -q -F "<!-- reviewed-commit: $want -->" || exit 1
    fi
    is_complete_report "$f" || exit 1
    exit 0
fi

mkdir -p "$OUT_DIR"
chmod 700 "$OUT_DIR"

SHA=$(git -C "$REPO" rev-parse --verify "${1:-HEAD}^{commit}")
SHORT=${SHA:0:7}

# --- one review at a time; wait instead of dropping -------------------------------------------
lock_is_stale() {
    local holder
    holder=$(cat "$LOCK/pid" 2>/dev/null || echo "")
    if [[ -n "$holder" ]]; then
        ! kill -0 "$holder" 2>/dev/null
        return
    fi
    # No pid recorded: the creator died between mkdir and writing the pid, or is about to write it.
    local age=$(( $(date +%s) - $(stat -f %m "$LOCK" 2>/dev/null || date +%s) ))
    (( age > 120 ))
}
acquire_lock() {
    local waited=0
    while ! mkdir "$LOCK" 2>/dev/null; do
        if lock_is_stale; then
            rm -f "$LOCK/pid"
            rmdir "$LOCK" 2>/dev/null || true
            continue
        fi
        (( waited >= 1500 )) && return 1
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
TMPWORK=""
cleanup() {
    if [[ -n "$WORKTREE" ]]; then
        git -C "$REPO" worktree remove --force "$WORKTREE" >/dev/null 2>&1 || true
    fi
    if [[ -n "$TMPWORK" ]]; then
        rm -f "$TMPWORK/raw.md"
        rmdir "$TMPWORK" 2>/dev/null || true
    fi
    rm -f "$LOCK/pid"
    rmdir "$LOCK" 2>/dev/null || true
}
trap cleanup EXIT

git -C "$REPO" fetch --quiet upstream 2>/dev/null || true
WORKTREE=$(mktemp -d "${TMPDIR:-/tmp}/codex-review-$SHORT-XXXXXX")
git -C "$REPO" worktree add --quiet --detach "$WORKTREE" "$SHA"
TMPWORK=$(mktemp -d "${TMPDIR:-/tmp}/codex-review-out-XXXXXX")
RAW="$TMPWORK/raw.md"

STAMP=$(date +%Y%m%d-%H%M%S)
REPORT="$OUT_DIR/review-$STAMP-$SHORT.md"
RUNLOG="$OUT_DIR/review-$STAMP-$SHORT.log"

# Repository paths (worktree, main checkout, and their /private-resolved forms) → relative.
relativize() {
    local wt_real repo_real
    wt_real=$(cd "$WORKTREE" && pwd -P)
    repo_real=$(cd "$REPO" && pwd -P)
    perl -pe '
        BEGIN { @p = sort { length($b) <=> length($a) } grep { length } @ARGV; @ARGV = () }
        for my $p (@p) { s/\Q$p\E\/?//g }
    ' "$WORKTREE" "$wt_real" "$REPO" "$repo_real"
}

set +e
{
    cat "$REPO/scripts/codex-review-prompt.md"
    echo
    echo "Commit under review: $SHA (HEAD of this worktree). Review exactly this commit."
    echo "Refer to files by repository-relative paths (e.g. scripts/x.sh:12), not absolute paths."
} | codex exec -s read-only -C "$WORKTREE" -o "$RAW" - 2>&1 | relativize | "$REDACT" > "$RUNLOG"
CODEX_STATUS=${PIPESTATUS[1]}
set -e

# Only the relativized + redacted form is ever stored.
if [[ -e "$RAW" ]]; then
    relativize < "$RAW" | "$REDACT" > "$REPORT.tmp"
else
    : > "$REPORT.tmp"
fi

if [[ "$CODEX_STATUS" -ne 0 ]] || ! is_complete_report "$REPORT.tmp"; then
    mv "$REPORT.tmp" "${REPORT%.md}.incomplete.md"
    echo "Codex review of $SHORT is incomplete (codex exit $CODEX_STATUS; last line is not a valid VERDICT)." >&2
    echo "Diagnostic log (redacted): ~/Library/Logs/BoringNotchAI/reviews/$(basename "$RUNLOG")" >&2
    exit 4
fi

{ echo "<!-- reviewed-commit: $SHA -->"; cat "$REPORT.tmp"; } > "$REPORT"
rm -f "$REPORT.tmp"
ln -sf "$REPORT" "$OUT_DIR/latest.md"
echo "$REPORT"
