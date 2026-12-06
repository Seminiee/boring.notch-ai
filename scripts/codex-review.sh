#!/bin/bash
# Run an independent, read-only Codex review of this branch against upstream/main.
#
#   scripts/codex-review.sh            # review HEAD
#
# Report: ~/Library/Logs/BoringNotchAI/reviews/review-<time>-<sha>.md (latest.md points to it)
# Prompt: scripts/codex-review-prompt.md
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
OUT_DIR="$HOME/Library/Logs/BoringNotchAI/reviews"
LOCK="$OUT_DIR/.lock"
mkdir -p "$OUT_DIR"

# One review at a time.
if ! mkdir "$LOCK" 2>/dev/null; then
    echo "A Codex review is already running ($LOCK). Skipping." >&2
    exit 3
fi
trap 'rmdir "$LOCK" 2>/dev/null || true' EXIT

cd "$REPO"
SHA=$(git rev-parse --short HEAD)
REPORT="$OUT_DIR/review-$(date +%Y%m%d-%H%M%S)-$SHA.md"
RUNLOG="${REPORT%.md}.log"

git fetch --quiet upstream 2>/dev/null || true

codex exec -s read-only -C "$REPO" -o "$REPORT" - < "$REPO/scripts/codex-review-prompt.md" > "$RUNLOG" 2>&1

if [[ ! -s "$REPORT" ]]; then
    echo "Codex review produced no report. See $RUNLOG" >&2
    exit 4
fi
ln -sf "$REPORT" "$OUT_DIR/latest.md"
echo "$REPORT"
