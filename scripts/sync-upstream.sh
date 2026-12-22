#!/bin/bash
# Bring the original boring.notch's new commits into this fork, by merge, on a separate branch.
#
#   scripts/sync-upstream.sh            # manual: check; if new: branch, merge, test, build
#   scripts/sync-upstream.sh --check    # manual, after resolving conflicts by hand: rerun the checks
#   scripts/sync-upstream.sh --finish   # manual, after trying it: fast-forward main, push
#   scripts/sync-upstream.sh --auto     # unattended (scripts/upstream-sync-agent.sh runs this weekly)
#
# Manual flow
#   1. Fetch upstream (TheBoredTeam/boring.notch). Nothing new → stop.
#   2. Create sync/upstream-<date> from main and `git merge --no-ff upstream/main`.
#      On conflicts it stops there, lists the files, and leaves the merge for you to resolve.
#   3. Check that this fork's settings survived (bundle id, in-app updates off, AI tab), run the
#      AI tests and a Release build. Nothing is installed or pushed.
#   4. Try it with scripts/install.sh; then --finish moves main (and feature/ai-control-center,
#      if it has nothing of its own) to the merge and pushes them.
#
# --auto (runs in its own clone, never in your working checkout)
#   Same merge + checks, based on origin/main. All pass → pushes the merge to origin main (and the
#   feature branch when it has nothing of its own). Conflicts → nothing is pushed. Checks fail →
#   the merge is pushed only as origin sync/upstream-<date> for you to look at. Every outcome is
#   logged to ~/Library/Logs/BoringNotchAI/upstream-sync.log and shown as a macOS notification.
#   Nothing is installed: after an update, `git pull && scripts/install.sh` in your checkout.
#
# Testing hooks: SYNC_REPO, SYNC_UPSTREAM_REF (default upstream/main), SYNC_NO_FETCH=1, SYNC_NO_NOTIFY=1.
set -euo pipefail

# SYNC_REPO: the --auto runner executes a temporary copy of this script against its clone.
REPO="${SYNC_REPO:-$(cd "$(dirname "$0")/.." && pwd)}"
cd "$REPO"
UPSTREAM_REF="${SYNC_UPSTREAM_REF:-upstream/main}"
FEATURE=feature/ai-control-center

die() { echo "$*" >&2; exit 1; }
require_clean() {
    # Untracked files count too: the build would include them although the commit does not.
    [[ -z "$(git status --porcelain)" ]] \
        || die "The working tree has uncommitted or untracked files. Commit, stash or remove them first."
}
fetch() {
    [[ "${SYNC_NO_FETCH:-0}" == 1 ]] && return 0
    # Explicit returns: `set -e` does not apply inside a function called as a condition.
    git fetch -q upstream || return 1
    git fetch -q origin || return 1
}
new_branch_name() {
    local name="sync/upstream-$(date +%Y%m%d)" n=2
    while git show-ref -q --verify "refs/heads/$name" || git show-ref -q --verify "refs/remotes/origin/$name"; do
        name="sync/upstream-$(date +%Y%m%d)-$n"; n=$((n + 1))
    done
    echo "$name"
}

# Fork settings, AI tests, Release build. Returns 0 when everything passes.
run_checks() {
    local problems=0 build_dir
    echo "==> Checking this fork's settings…"
    grep -q "PRODUCT_BUNDLE_IDENTIFIER = com.seminiee.boringnotch.ai;" boringNotch.xcodeproj/project.pbxproj \
        || { echo "  ✗ bundle id is no longer com.seminiee.boringnotch.ai (project.pbxproj)" >&2; problems=1; }
    grep -q "startingUpdater: false" boringNotch/boringNotchApp.swift \
        || { echo "  ✗ in-app updates are no longer disabled (boringNotchApp.swift startingUpdater)" >&2; problems=1; }
    grep -q "case ai" boringNotch/enums/generic.swift 2>/dev/null \
        || { echo "  ✗ the AI tab case is missing (enums/generic.swift)" >&2; problems=1; }
    if (( problems == 0 )); then echo "  ✓ bundle id, updates off, AI tab"; fi

    echo "==> Running the AI tests…"
    if (cd AIControlCenterTests && swift test > /dev/null 2>&1); then
        echo "  ✓ tests pass"
    else
        echo "  ✗ tests failed: cd AIControlCenterTests && swift test" >&2; problems=1
    fi

    echo "==> Release build (about a minute)…"
    build_dir=$(mktemp -d "${TMPDIR:-/tmp}/boringnotch-sync-build-XXXXXX")
    if xcodebuild -project boringNotch.xcodeproj -scheme boringNotch -configuration Release \
            -destination 'platform=macOS' -derivedDataPath "$build_dir" CODE_SIGNING_ALLOWED=NO \
            build > "$build_dir/build.log" 2>&1; then
        echo "  ✓ build succeeds"
        rm -rf "$build_dir"
    else
        grep -E "error:" "$build_dir/build.log" | head -20 >&2
        echo "  ✗ build failed. Log: $build_dir/build.log" >&2; problems=1
    fi
    return "$problems"
}

manual_result() {
    local branch=$1 ok=$2
    echo
    if [[ "$ok" != 0 ]]; then
        echo "Problems found on $branch (see above). main is unchanged." >&2
        echo "Fix them on this branch and commit, or give up: git switch main && git branch -D $branch" >&2
        exit 1
    fi
    # --finish accepts exactly this commit (review round 12, P1-7).
    [[ "$(git rev-parse HEAD)" == "$tested" && -z "$(git status --porcelain)" ]] \
        || die "The tree changed while it was being checked. Run: scripts/sync-upstream.sh --check"
    git config boringnotch.syncpassed "$tested"
    echo "All checks passed on $branch. main is unchanged and nothing was pushed."
    echo "Next: scripts/install.sh   → use the app for a while"
    echo "Then: scripts/sync-upstream.sh --finish   (or give up: git switch main && git branch -D $branch)"
}

# ----------------------------------------------------------------------------------------------
auto_mode() {
    local log_dir="$HOME/Library/Logs/BoringNotchAI" branch new base ok
    mkdir -p "$log_dir"
    exec >> "$log_dir/upstream-sync.log" 2>&1
    echo
    echo "=== $(date '+%Y-%m-%d %H:%M:%S') upstream sync (auto)"

    notify() {
        echo "→ $1"
        [[ "${SYNC_NO_NOTIFY:-0}" == 1 ]] && return 0
        /usr/bin/osascript -e "display notification \"$1\" with title \"Boring Notch AI\" subtitle \"원본 업데이트\"" \
            >/dev/null 2>&1 || true
    }

    # It discards local state (reset --hard), so only in the job's own clone (review round 12, P1-5).
    if [[ "$(git config --get boringnotch.syncclone || true)" != "true" ]]; then
        echo "Refusing --auto: $REPO is not the sync job's clone (set up by scripts/upstream-sync-agent.sh install)."
        return 1
    fi
    SYNC_LOCK="$REPO/.git/upstream-sync.lock"   # global: the EXIT trap runs after this function
    if ! mkdir "$SYNC_LOCK" 2>/dev/null; then
        echo "Another sync is running (or $SYNC_LOCK was left behind). Skipping."
        return 0
    fi
    trap 'rmdir "$SYNC_LOCK" 2>/dev/null || true' EXIT

    if ! fetch; then
        notify "원본/내 저장소를 가져오지 못했습니다 (네트워크 또는 SSH). 다음 주기에 다시 시도합니다."
        return 1
    fi
    base=$(git rev-parse origin/main)
    new=$(git rev-list --count "$base..$UPSTREAM_REF")
    if [[ "$new" -eq 0 ]]; then
        echo "Up to date (origin/main $(git rev-parse --short "$base"))."
        return 0
    fi
    echo "$new new upstream commit(s):"
    git log --oneline --no-merges "$base..$UPSTREAM_REF" | head -30

    # The clone is ours alone: discard whatever state an interrupted run left.
    git merge --abort >/dev/null 2>&1 || true
    git reset -q --hard
    branch=$(new_branch_name)
    git switch -q -C "$branch" "$base"

    if ! git merge -q --no-ff "$UPSTREAM_REF" -m "Merge upstream boring.notch ($(git rev-parse --short "$UPSTREAM_REF"))"; then
        echo "Conflicts in:"; git diff --name-only --diff-filter=U | sed 's/^/    /'
        git merge --abort
        git switch -q --detach "$base"; git branch -q -D "$branch"
        notify "원본 업데이트 ${new}개가 우리 코드와 충돌합니다. 내 checkout에서 scripts/sync-upstream.sh 로 직접 합쳐 주세요."
        return 0
    fi

    ok=0; run_checks || ok=1
    if [[ "$ok" != 0 ]]; then
        git push -q origin "$branch"
        git switch -q --detach "$base"; git branch -q -D "$branch"
        notify "원본 업데이트를 합쳤지만 확인(설정·테스트·빌드)에 실패해 main에는 반영하지 않았습니다. 브랜치 $branch 를 확인해 주세요."
        return 0
    fi

    if ! git push -q origin "HEAD:main"; then
        notify "확인은 통과했지만 main push에 실패했습니다 (그 사이 main이 바뀌었을 수 있음). 다음 주기에 다시 시도합니다."
        git switch -q --detach "$base"; git branch -q -D "$branch"
        return 1
    fi
    if git show-ref -q --verify "refs/remotes/origin/$FEATURE" \
            && git merge-base --is-ancestor "origin/$FEATURE" HEAD; then
        git push -q origin "HEAD:$FEATURE"
        echo "Moved $FEATURE to the merge as well."
    elif git show-ref -q --verify "refs/remotes/origin/$FEATURE"; then
        echo "$FEATURE has its own commits; left as is (merge main into it)."
    fi
    git fetch -q origin
    git switch -q --detach HEAD; git branch -q -D "$branch"
    notify "원본 업데이트 ${new}개를 main에 반영했습니다. 내 checkout에서 git pull 후 scripts/install.sh 로 설치하세요."
}

# ----------------------------------------------------------------------------------------------
case "${1:-}" in
--auto)
    auto_mode
    exit $?
    ;;
--check)
    require_clean
    branch=$(git symbolic-ref --short HEAD)
    [[ "$branch" == sync/upstream-* ]] || die "Run --check on the sync/upstream-* branch (now on $branch)."
    tested=$(git rev-parse HEAD)
    ok=0; run_checks || ok=1
    manual_result "$branch" "$ok"
    exit 0
    ;;
--finish)
    require_clean
    branch=$(git symbolic-ref --short HEAD)
    [[ "$branch" == sync/upstream-* ]] || die "Run --finish on the sync/upstream-* branch (now on $branch)."
    git merge-base --is-ancestor main HEAD || die "main has moved since this sync branch was made; sync again."
    [[ "$(git config --get boringnotch.syncpassed || true)" == "$(git rev-parse HEAD)" ]] \
        || die "This commit has not passed the checks. Run: scripts/sync-upstream.sh --check"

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
    git config --unset boringnotch.syncpassed || true
    echo "==> Deleted local branch $branch. You are on main."
    exit 0
    ;;
"") ;;
*) die "Usage: scripts/sync-upstream.sh [--check | --finish | --auto]" ;;
esac

# --- manual ----------------------------------------------------------------------------------
require_clean
echo "==> Fetching the original repository…"
fetch
if git show-ref -q --verify refs/remotes/origin/main && ! git merge-base --is-ancestor origin/main main; then
    die "origin/main has commits your main lacks (maybe the weekly auto sync merged an update). Run: git switch main && git pull --ff-only"
fi

new=$(git rev-list --count "main..$UPSTREAM_REF")
if [[ "$new" -eq 0 ]]; then
    echo "==> Up to date: the original repository has no commits that main lacks."
    exit 0
fi

echo "==> $new new upstream commit(s):"
git log --oneline --no-merges "main..$UPSTREAM_REF" | head -30
if (( new > 30 )); then echo "    …"; fi

branch=$(new_branch_name)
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

tested=$(git rev-parse HEAD)
ok=0; run_checks || ok=1
manual_result "$branch" "$ok"
