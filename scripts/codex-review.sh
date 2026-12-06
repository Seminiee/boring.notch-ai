#!/bin/bash
# Run an independent, read-only Codex review of ONE commit against upstream/main.
#
#   scripts/codex-review.sh [<commit>]     # default: HEAD, resolved once at start
#
# The commit is checked out into a temporary detached worktree, so later edits or commits in
# the main checkout cannot change what is reviewed. Reports name the exact commit reviewed.
#
# Report: ~/Library/Logs/BoringNotchAI/reviews/review-<time>-<sha>.md (latest.md points to it)
# Prompt: scripts/codex-review-prompt.md
set -euo pipefail
umask 077

REPO="$(cd "$(dirname "$0")/.." && pwd)"
OUT_DIR="$HOME/Library/Logs/BoringNotchAI/reviews"
LOCK="$OUT_DIR/.lock"
mkdir -p "$OUT_DIR"
chmod 700 "$OUT_DIR"

SHA=$(git -C "$REPO" rev-parse --verify "${1:-HEAD}^{commit}")
SHORT=${SHA:0:7}

# One review at a time.
if ! mkdir "$LOCK" 2>/dev/null; then
    echo "A Codex review is already running. Skipping $SHORT." >&2
    exit 3
fi
WORKTREE=""
cleanup() {
    if [[ -n "$WORKTREE" ]]; then
        git -C "$REPO" worktree remove --force "$WORKTREE" >/dev/null 2>&1 || true
    fi
    rmdir "$LOCK" 2>/dev/null || true
}
trap cleanup EXIT

git -C "$REPO" fetch --quiet upstream 2>/dev/null || true
WORKTREE=$(mktemp -d "${TMPDIR:-/tmp}/codex-review-$SHORT-XXXXXX")
git -C "$REPO" worktree add --quiet --detach "$WORKTREE" "$SHA"

REPORT="$OUT_DIR/review-$(date +%Y%m%d-%H%M%S)-$SHORT.md"
RUNLOG="${REPORT%.md}.log"
{
    cat "$REPO/scripts/codex-review-prompt.md"
    echo
    echo "Commit under review: $SHA (HEAD of this worktree). Review exactly this commit."
} | codex exec -s read-only -C "$WORKTREE" -o "$REPORT" - > "$RUNLOG" 2>&1 || true

if [[ ! -s "$REPORT" ]]; then
    echo "Codex review produced no report for $SHORT. Diagnostic log: ${RUNLOG/#$HOME/~}" >&2
    exit 4
fi
# Record the reviewed commit inside the report itself.
{ echo "<!-- reviewed-commit: $SHA -->"; cat "$REPORT"; } > "$REPORT.tmp" && mv "$REPORT.tmp" "$REPORT"
ln -sf "$REPORT" "$OUT_DIR/latest.md"
echo "$REPORT"
