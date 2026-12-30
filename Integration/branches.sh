#!/bin/bash
# Local, disposable repositories only. No real remote, credentials, application or release.
set -euo pipefail
src=$(cd "$(dirname "$0")/.." && pwd -P)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_ALLOW_PROTOCOL=file
export GIT_AUTHOR_NAME=Test GIT_AUTHOR_EMAIL=test@example.invalid GIT_COMMITTER_NAME=Test GIT_COMMITTER_EMAIL=test@example.invalid
cd "$work"
repos=(XPinCore XPinPerfTest XPinChargeTest)
refuse() { if "$@" >"$work/refusal" 2>&1; then echo "应当拒绝：$*" >&2; exit 1; fi; }
on_branch() {
    local repo
    for repo in "${repos[@]}"; do
        [[ $(git -C "$work/$repo" branch --show-current) == "$1" ]]
    done
}
for repo in "${repos[@]}"; do
    git init -q -b main "$repo"
    for remote in origin gitee; do
        git init -q --bare -b main "$repo-$remote.git"
        git -C "$repo" remote add "$remote" "$work/$repo-$remote.git"
    done
    echo 1.2.3 > "$repo/VERSION"
    if [[ $repo == XPinCore ]]; then
        cp "$src/check-release.sh" "$repo"
    fi
    git -C "$repo" add .
    git -C "$repo" commit -qm stable
    git -C "$repo" tag v1.2.3
    git -C "$repo" switch -qc dev
    echo dev > "$repo/new"
    if [[ $repo == XPinCore ]]; then cp "$src/xpin.sh" "$src/update-dev.sh" "$repo"; fi
    git -C "$repo" add .
    git -C "$repo" commit -qm dev
done
cd XPinCore
./xpin.sh setup
cd ../XPinPerfTest
git xpin status
refuse ../XPinCore/check-release.sh "$PWD"
touch ../XPinChargeTest/unsaved
refuse git xpin main
on_branch dev
mv ../XPinChargeTest/unsaved "$work/saved"
git -C ../XPinChargeTest worktree add -q "$work/occupied" main
refuse git xpin main
on_branch dev
git -C ../XPinChargeTest worktree remove "$work/occupied"
git xpin main
on_branch main
[[ ! -e ../XPinCore/xpin.sh ]]
refuse git xpin install
../XPinCore/check-release.sh "$PWD"
../XPinCore/check-release.sh "$PWD" --publish 1.2.3
refuse ../XPinCore/check-release.sh "$PWD" --publish 1.2.4
touch ../XPinCore/dirty
refuse ../XPinCore/check-release.sh "$PWD"
mv ../XPinCore/dirty "$work/dirty"
bundle="$work/stable.app"
mkdir -p "$bundle/Contents/Resources"
plist="$bundle/Contents/Info.plist"
core_plist="$bundle/Contents/Resources/XPinCoreVersion.plist"
plutil -create xml1 "$plist"
plutil -create xml1 "$core_plist"
plutil -insert XPinSourceRevision -string "$(git rev-parse HEAD)" "$plist"
plutil -insert Revision -string "$(git -C ../XPinCore rev-parse --short=10 HEAD)" "$core_plist"
../XPinCore/check-release.sh "$PWD" --package "$bundle"
plutil -replace XPinSourceRevision -string wrong "$plist"
refuse ../XPinCore/check-release.sh "$PWD" --package "$bundle"
git xpin dev
on_branch dev
git xpin sync >"$work/sync-log" 2>&1 || { cat "$work/sync-log"; exit 1; }
for repo in "${repos[@]}"; do
    for remote in origin gitee; do
        [[ $(git -C "../$repo-$remote.git" rev-parse dev) == "$(git -C "../$repo" rev-parse dev)" ]]
        [[ $(git -C "../$repo-$remote.git" for-each-ref --format='%(refname)') == refs/heads/dev ]]
    done
    [[ $(git -C "../$repo" rev-parse main) == "$(git -C "../$repo" rev-parse v1.2.3)" ]]
done
echo "PASS 三库切换、未提交保护、失败回退、离线双端同步、正式分支和版本检查"
