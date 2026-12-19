#!/bin/bash
# Bring the original boring.notch's new commits into this fork, by merge, on a separate branch.
#
#   scripts/sync-upstream.sh            # check; if upstream has new commits: branch, merge, test, build
#   scripts/sync-upstream.sh --check    # after resolving conflicts by hand: rerun the checks
#   scripts/sync-upstream.sh --finish   # after trying it: fast-forward main to the sync branch, push
#
# Flow
#   1. Fetch upstream (TheBoredTeam/boring.notch). Nothing new → stop.
#   2. Create sync/upstream-<date> from main and `git merge --no-ff upstream/main`.
#      On conflicts it stops there, lists the files, and leaves the merge for you to resolve.
#   3. Check that this fork's settings survived (bundle id, in-app updates off), run the AI tests,
#      and do a Release build. Nothing is installed or pushed.
#   4. You try it with scripts/install.sh. If it is fine, --finish moves main (and
#      feature/ai-control-center, if it has nothing of its own) to the merge and pushes them.
#
# Testing hooks: SYNC_UPSTREAM_REF (default upstream/main), SYNC_NO_FETCH=1.
set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO"
UPSTREAM_REF="${SYNC_UPSTREAM_REF:-upstream/main}"
FEATURE=feature/ai-control-center

die() { echo "$*" >&2; exit 1; }
require_clean() {
    [[ -z "$(git status --porcelain --untracked-files=no)" ]] \
        || die "The working tree has uncommitted changes. Commit or stash them first."
}

run_checks() {
    local branch=$1 problems=0
    echo "==> Checking this fork's settings…"
    grep -q "PRODUCT_BUNDLE_IDENTIFIER = com.seminiee.boringnotch.ai;" boringNotch.xcodeproj/project.pbxproj \
        || { echo "  ✗ bundle id is no longer com.seminiee.boringnotch.ai (project.pbxproj)" >&2; problems=1; }
    grep -q "startingUpdater: false" boringNotch/boringNotchApp.swift \
        || { echo "  ✗ in-app updates are no longer disabled (boringNotchApp.swift startingUpdater)" >&2; problems=1; }
    grep -q "case ai" boringNotch/enums/generic.swift 2>/dev/null \
        || { echo "  ✗ the AI tab case is missing (enums/generic.swift)" >&2; problems=1; }
    (( problems == 0 )) && echo "  ✓ bundle id, updates off, AI tab"

    echo "==> Running the AI tests…"
    if ! (cd AIControlCenterTests && swift test > /dev/null 2>&1); then
        echo "  ✗ tests failed: cd AIControlCenterTests && swift test" >&2; problems=1
    else
        echo "  ✓ tests pass"
    fi

    echo "==> Release build (about a minute)…"
    BUILD_DIR=$(mktemp -d "${TMPDIR:-/tmp}/boringnotch-sync-build-XXXXXX")
    if ! xcodebuild -project boringNotch.xcodeproj -scheme boringNotch -configuration Release \
            -destination 'platform=macOS' -derivedDataPath "$BUILD_DIR" CODE_SIGNING_ALLOWED=NO \
            build > "$BUILD_DIR/build.log" 2>&1; then
        grep -E "error:" "$BUILD_DIR/build.log" | head -20 >&2
        echo "  ✗ build failed. Log: $BUILD_DIR/build.log" >&2; problems=1
    else
        echo "  ✓ build succeeds"
    fi

    echo
    if (( problems )); then
        echo "Problems found on $branch (see above). main is unchanged." >&2
        echo "Fix them on this branch and commit, or give up: git switch main && git branch -D $branch" >&2
        exit 1
    fi
    echo "All checks passed on $branch. main is unchanged and nothing was pushed."
    echo "Next: scripts/install.sh   → use the app for a while"
    echo "Then: scripts/sync-upstream.sh --finish   (or give up: git switch main && git branch -D $branch)"
}

# ----------------------------------------------------------------------------------------------
if [[ "${1:-}" == "--check" ]]; then
    require_clean
    branch=$(git symbolic-ref --short HEAD)
    [[ "$branch" == sync/upstream-* ]] || die "Run --check on the sync/upstream-* branch (now on $branch)."
    run_checks "$branch"
    exit $?
fi
if [[ "${1:-}" == "--finish" ]]; then
    require_clean
    branch=$(git symbolic-ref --short HEAD)
    [[ "$branch" == sync/upstream-* ]] || die "Run --finish on the sync/upstream-* branch (now on $branch)."
    git merge-base --is-ancestor main HEAD || die "main has moved since this sync branch was made; sync again."

    git switch -q main
    git merge -q --ff-only "$branch"
    git push -q origin main
    echo "==> main now includes the upstream changes and is pushed."

    if git show-ref -q --verify "refs/heads/$FEATURE"; then
        if git merge-base --is-ancestor "$FEATURE" main; then
            git branch -f "$FEATURE" main
            git push -q origin "$FEATURE"
            echo "==> $FEATURE moved to main as well."
        else
            echo "Note: $FEATURE has commits that are not on main; merge main into it yourself." >&2
        fi
    fi
    git branch -d "$branch" >/dev/null
    echo "==> Deleted local branch $branch. You are on main."
    exit 0
fi
[[ $# -eq 0 ]] || die "Usage: scripts/sync-upstream.sh [--check | --finish]"

# ----------------------------------------------------------------------------------------------
require_clean
if [[ "${SYNC_NO_FETCH:-0}" != 1 ]]; then
    echo "==> Fetching the original repository…"
    git fetch -q upstream
fi

new=$(git rev-list --count "main..$UPSTREAM_REF")
if [[ "$new" -eq 0 ]]; then
    echo "==> Up to date: the original repository has no commits that main lacks."
    exit 0
fi

echo "==> $new new upstream commit(s):"
git log --oneline --no-merges "main..$UPSTREAM_REF" | head -30
(( new > 30 )) && echo "    …"

branch="sync/upstream-$(date +%Y%m%d)"
n=2
while git show-ref -q --verify "refs/heads/$branch"; do
    branch="sync/upstream-$(date +%Y%m%d)-$n"; n=$((n + 1))
done
git switch -q -c "$branch" main
echo "==> Created $branch from main. Merging…"

if ! git merge -q --no-ff "$UPSTREAM_REF" -m "Merge upstream boring.notch ($(git rev-parse --short "$UPSTREAM_REF"))"; then
    echo >&2
    echo "Conflicts — the merge is left in progress on $branch. Files:" >&2
    git diff --name-only --diff-filter=U | sed 's/^/    /' >&2
    echo >&2
    echo "Resolve them, then: git add <files> && git commit --no-edit && scripts/sync-upstream.sh --check" >&2
    echo "Or give up:         git merge --abort && git switch main && git branch -D $branch" >&2
    exit 2
fi

run_checks "$branch"
