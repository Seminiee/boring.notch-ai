#!/bin/bash
# Claude Code PostToolUse hook (async, asyncRewake) for Bash commands matching `git push*`.
#
# Reviews exactly what the push updated: it reads git's own push report from the tool output
# ("To <url>" followed by "old..new  src -> dst" / "* [new branch]  src -> dst" lines), maps the
# URL to a remote, and takes each updated branch's commit from refs/remotes/<remote>/<dst>,
# which git updates on a successful push. Tags, deletions, rejected refs and `main` are skipped.
# Each commit is reviewed once (a complete report for it already exists → skipped).
#
# Exit 2 wakes Claude with the report(s) on stderr; exit 0 = nothing to do.
# CODEX_REVIEW_HOOK_DRY=1 prints the commits it would review and exits 0 (for testing).
set -uo pipefail
umask 077

INPUT=$(cat)
REPO="${CLAUDE_PROJECT_DIR:-$(cd "$(dirname "$0")/.." && pwd)}"
OUT_DIR="$HOME/Library/Logs/BoringNotchAI/reviews"
mkdir -p "$OUT_DIR" && chmod 700 "$OUT_DIR"

# Lines "<remote> <branch> <sha>" for every branch this push updated.
# (The Python program is passed with -c; stdin carries the hook's JSON input.)
FIND_TARGETS=$(cat <<'PY'
import json, re, subprocess, sys

repo = sys.argv[1]
data = json.load(sys.stdin)
cmd = data.get("tool_input", {}).get("command", "")
if "git push" not in cmd or "--dry-run" in cmd or re.search(r"\s-n(\s|$)", cmd):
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

text = "\n".join(strings(data.get("tool_response", {})))
line_re = re.compile(r"^\s*([ +*=!-])?\s*(\[[^\]]+\]|[0-9a-f]+\.{2,3}[0-9a-f]+)\s+(\S+)\s+->\s+(\S+)")
remote = None
seen = set()
for raw in text.splitlines():
    to = re.match(r"^To (\S+)", raw.strip())
    if to:
        remote = remotes.get(norm(to.group(1)))
        continue
    m = line_re.match(raw)
    if not m or remote is None:
        continue
    flag, summary, _src, dst = m.groups()
    if flag == "!" or summary in ("[new tag]", "[deleted]", "[rejected]", "[remote rejected]", "[up to date]"):
        continue
    branch = dst[len("refs/heads/"):] if dst.startswith("refs/heads/") else dst
    if dst.startswith("refs/tags/") or branch == "main":
        continue
    sha = git("rev-parse", "--verify", "--quiet", f"refs/remotes/{remote}/{branch}")
    if not sha:
        continue  # not a branch (e.g. a tag), or no remote-tracking ref
    new = summary.split("..")[-1].lstrip(".") if ".." in summary else ""
    if new and not sha.startswith(new):
        continue  # tracking ref does not match what this push reported
    if (remote, branch, sha) not in seen:
        seen.add((remote, branch, sha))
        print(remote, branch, sha)
PY
)
TARGETS=$(printf '%s' "$INPUT" | /usr/bin/python3 -I -c "$FIND_TARGETS" "$REPO")

[[ -z "$TARGETS" ]] && exit 0

if [[ "${CODEX_REVIEW_HOOK_DRY:-0}" == 1 ]]; then
    printf '%s\n' "$TARGETS"
    exit 0
fi

ERR="$OUT_DIR/hook-last-error.txt"
OUTPUT=""
WAKE=0
while read -r remote branch sha; do
    [[ -z "$sha" ]] && continue
    if ls "$OUT_DIR"/review-*-"${sha:0:7}".md >/dev/null 2>&1; then
        continue   # already reviewed completely
    fi
    if REPORT=$("$REPO/scripts/codex-review.sh" "$sha" 2>"$ERR"); then
        OUTPUT+="[Codex auto-review finished for $remote/$branch @ ${sha:0:7} (reviewed commit $sha)]"$'\n'
        OUTPUT+="Report file: ${REPORT/#$HOME/~}"$'\n'
        OUTPUT+="Verify each finding against the code before acting; record the round in docs/REVIEW_HANDOFF.md §8."$'\n'
        OUTPUT+="----- report -----"$'\n'
        OUTPUT+="$(head -c 20000 "$REPORT")"$'\n'
    else
        code=$?
        OUTPUT+="[Codex auto-review NOT COMPLETED for $remote/$branch @ ${sha:0:7} (exit $code)]"$'\n'
        OUTPUT+="$(head -c 2000 "$ERR" 2>/dev/null)"$'\n'
    fi
    WAKE=1
done <<< "$TARGETS"

if [[ "$WAKE" == 1 ]]; then
    printf '%s' "$OUTPUT" >&2
    exit 2
fi
exit 0
