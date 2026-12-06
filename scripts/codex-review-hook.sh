#!/bin/bash
# Claude Code PostToolUse hook (async, asyncRewake) for Bash commands matching `git push*`.
#
# Invariants
# - Reviews exactly the commits this push put on the remote. They are read from git's own push
#   report (human "old..new src -> dst" / "* [new branch] src -> dst" lines, or --porcelain
#   "flag<TAB>src:dst<TAB>summary" lines) and resolved through the reflog of
#   refs/remotes/<remote>/<branch>: the entry with old..new from the report, or for a new branch
#   the entry that created the ref. A later push to the same branch cannot be mistaken for it.
# - Tags, deletions, rejected / up-to-date refs, `main` and --dry-run are not reviewed.
# - `git push --no-verify` skips the review (used for pushes that need none: docs, tooling).
# - If a push happened but its commit cannot be determined, Claude is woken with a notice instead
#   of silently skipping it.
# - A commit with a COMPLETE report (scripts/codex-review.sh --check) is not reviewed again.
#
# Exit 2 wakes Claude (reports / notices on stderr); exit 0 = nothing to do.
# CODEX_REVIEW_HOOK_DRY=1 prints the decision lines and exits 0 (for testing).
set -uo pipefail
umask 077

INPUT=$(cat)
REPO="${CLAUDE_PROJECT_DIR:-$(cd "$(dirname "$0")/.." && pwd)}"
OUT_DIR="$HOME/Library/Logs/BoringNotchAI/reviews"
mkdir -p "$OUT_DIR" && chmod 700 "$OUT_DIR"

# Output lines: "REVIEW <remote> <branch> <sha>" | "UNRESOLVED <remote> <branch> <summary>" | "UNKNOWN"
# (The Python program is passed with -c; stdin carries the hook's JSON input.)
FIND_TARGETS=$(cat <<'PY'
import json, os, re, subprocess, sys

repo = sys.argv[1]
data = json.load(sys.stdin)
cmd = data.get("tool_input", {}).get("command", "")
# The push may be one step of a compound command ("git commit … && git push 2>&1 | tail -1").
# Look at each simple command; a dry run is judged only within the push command itself.
segments = [seg.strip() for seg in re.split(r"&&|\|\||;|\||\n", cmd)]
pushes = [seg for seg in segments if re.match(r"^git\s+push\b", seg)]
real_pushes = [seg for seg in pushes
               if "--dry-run" not in seg.split() and not re.search(r"(^|\s)-[A-Za-z]*n[A-Za-z]*(\s|$)", seg)
               and "--no-verify" not in seg.split()]
if not real_pushes:
    sys.exit(0)

def strings(value):
    if isinstance(value, str):
        yield value
    elif isinstance(value, dict):
        for v in value.values():
            yield from strings(v)
    elif isinstance(value, list):
        for v in value:
            yield from strings(v)

def git(*args):
    return subprocess.run(["git", "-C", repo, *args], capture_output=True, text=True).stdout.strip()

def norm(url):
    # git prints "To github.com:owner/repo.git" for "git@github.com:owner/repo.git"
    url = url.strip()
    url = re.sub(r"^[a-z+]+://", "", url)
    url = re.sub(r"^[^@/]+@", "", url)
    url = re.sub(r"\.git/?$", "", url)
    return url.replace(":", "/", 1).rstrip("/").lower()

remotes = {}
for name in git("remote").split():
    for url in git("remote", "get-url", "--all", name).splitlines() + git("remote", "get-url", "--push", "--all", name).splitlines():
        remotes[norm(url)] = name

ZERO = "0" * 40
def resolve(remote, branch, summary):
    rel = git("rev-parse", "--git-path", f"logs/refs/remotes/{remote}/{branch}")
    path = rel if os.path.isabs(rel) else os.path.join(repo, rel)
    try:
        entries = [l.split("\t")[0].split()[:2] for l in open(path, encoding="utf-8", errors="replace")]
    except OSError:
        return None
    entries = [e for e in entries if len(e) == 2]
    m = re.match(r"^([0-9a-f]+)\.{2,3}([0-9a-f]+)$", summary)
    for old, new in reversed(entries):
        if m and old.startswith(m.group(1)) and new.startswith(m.group(2)):
            return new
        if summary == "[new branch]" and old == ZERO and new != ZERO:
            return new
    return None

text = "\n".join(strings(data.get("tool_response", {})))
human = re.compile(r"^\s*([ +*=!-])?\s*(\[[^\]]+\]|[0-9a-f]{4,}\.{2,3}[0-9a-f]{4,})\s+(\S+)\s+->\s+(\S+)")
porcelain = re.compile(r"^([ +*=!-])\t([^\t]*):([^\t]+)\t(.+)$")
SKIP = {"[new tag]", "[deleted]", "[rejected]", "[remote rejected]", "[up to date]"}

remote = None
recognized = False
out = []
for raw in text.splitlines():
    to = re.match(r"^To (\S+)", raw.strip())
    if to:
        remote = remotes.get(norm(to.group(1)))
        continue
    if re.match(r"^\s*-\s*\[deleted\]\s+\S+", raw):
        recognized = True   # branch deletion: nothing to review
        continue
    pm = porcelain.match(raw)
    hm = None if pm else human.match(raw)
    if pm:
        flag, _src, dst, summary = pm.groups()
    elif hm:
        flag, summary, _src, dst = hm.groups()
    else:
        continue
    summary = summary.split(" (")[0].strip()
    recognized = True
    if flag in ("!", "=") or summary in SKIP or dst.startswith("refs/tags/"):
        continue
    branch = dst[len("refs/heads/"):] if dst.startswith("refs/heads/") else dst
    if branch == "main":
        continue
    if remote is None:
        # The "To <url>" line can be cut off (e.g. `git push 2>&1 | tail -1`). Accept the push only
        # if exactly one remote's reflog has this exact update.
        hits = {(r, resolve(r, branch, summary)) for r in set(remotes.values())}
        hits = {(r, sha) for r, sha in hits if sha}
        if len(hits) == 1:
            r, sha = hits.pop()
            out.append(f"REVIEW {r} {branch} {sha}")
        else:
            out.append(f"UNRESOLVED ? {branch} {summary}")
        continue
    sha = resolve(remote, branch, summary)
    out.append(f"REVIEW {remote} {branch} {sha}" if sha else f"UNRESOLVED {remote} {branch} {summary}")

if not recognized and "Everything up-to-date" not in text:
    out.append("UNKNOWN")
seen = set()
for line in out:
    if line not in seen:
        seen.add(line)
        print(line)
PY
)
DECISIONS=$(printf '%s' "$INPUT" | /usr/bin/python3 -I -c "$FIND_TARGETS" "$REPO") || DECISIONS="UNKNOWN"   # never fail silently

[[ -z "$DECISIONS" ]] && exit 0
if [[ "${CODEX_REVIEW_HOOK_DRY:-0}" == 1 ]]; then
    printf '%s\n' "$DECISIONS"
    exit 0
fi

already_reviewed() {
    local f
    for f in "$OUT_DIR"/review-*-"${1:0:7}".md; do
        [[ -e "$f" ]] || continue
        "$REPO/scripts/codex-review.sh" --check "$f" "$1" && return 0   # full SHA must match
    done
    return 1
}

ERR="$OUT_DIR/hook-last-error.txt"
OUTPUT=""
WAKE=0
while read -r kind a b c; do
    case "$kind" in
        REVIEW)
            remote=$a branch=$b sha=$c
            already_reviewed "$sha" && continue
            if REPORT=$("$REPO/scripts/codex-review.sh" "$sha" 2>"$ERR"); then
                OUTPUT+="[Codex auto-review finished for $remote/$branch @ ${sha:0:7} (reviewed commit $sha)]"$'\n'
                OUTPUT+="Report file: ~/Library/Logs/BoringNotchAI/reviews/$(basename "$REPORT")"$'\n'
                OUTPUT+="Verify each finding against the code before acting; record the round in docs/REVIEW_HANDOFF.md §8."$'\n'
                OUTPUT+="----- report -----"$'\n'
                OUTPUT+="$(head -c 20000 "$REPORT")"$'\n'
            else
                code=$?
                OUTPUT+="[Codex auto-review NOT COMPLETED for $remote/$branch @ ${sha:0:7} (exit $code)]"$'\n'
                OUTPUT+="$(head -c 2000 "$ERR" 2>/dev/null | "$REPO/scripts/redact.pl")"$'\n'
            fi
            WAKE=1
            ;;
        UNRESOLVED)
            OUTPUT+="[Codex auto-review: push to ${a}/${b} detected but its commit could not be determined (${c}). Not reviewed. Run scripts/codex-review.sh <sha> for it.]"$'\n'
            WAKE=1
            ;;
        UNKNOWN)
            OUTPUT+="[Codex auto-review: a git push ran but its output had no ref lines (e.g. -q). Nothing was reviewed. Run scripts/codex-review.sh <sha> if commits were pushed.]"$'\n'
            WAKE=1
            ;;
    esac
done <<< "$DECISIONS"

if [[ "$WAKE" == 1 ]]; then
    printf '%s' "$OUTPUT" >&2
    exit 2
fi
exit 0
