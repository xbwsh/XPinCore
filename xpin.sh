#!/bin/bash
# Keep an installed copy outside the checkout so main -> dev works before the first release.
set -euo pipefail
fail() { echo "$*" >&2; exit 1; }
root=$(git rev-parse --show-toplevel)
cd "$root/.."
repos=(XPinCore XPinPerfTest XPinChargeTest)
for repo in "${repos[@]}"; do
    [[ -e "$repo/.git" ]] || fail "找不到同级仓库 $repo"
done

show_status() {
    local repo branch changes app plist channel version revision
    for repo in "${repos[@]}"; do
        branch=$(git -C "$repo" branch --show-current)
        changes=$(git -C "$repo" status --porcelain)
        printf '%-16s %-8s %s%s\n' "$repo" "${branch:-HEAD}" "$(git -C "$repo" rev-parse --short=10 HEAD)" "${changes:+  有未提交的文件}"
    done
    for app in "XPin PerfTest" "XPin ChargeTest"; do
        plist="/Applications/$app.app/Contents/Info.plist"
        [[ -f $plist ]] || continue
        channel=$(plutil -extract XPinBuildChannel raw "$plist" 2>/dev/null || echo unknown)
        version=$(plutil -extract CFBundleShortVersionString raw "$plist" 2>/dev/null || echo unknown)
        revision=$(plutil -extract XPinSourceRevision raw "$plist" 2>/dev/null || true)
        case "$channel" in
            development) channel=开发版 ;;
            release) channel=正式版 ;;
            *) channel=未知 ;;
        esac
        if [[ $revision == *-dirty ]]; then
            revision="${revision:0:10}（含本地修改）"
        else
            revision="${revision:0:10}"
        fi
        printf '%-16s %s   %s  %s\n' "$app" "$channel" "$version" "$revision"
    done
}

check_clean() {
    local changes
    changes=$(git -C "$1" status --porcelain)
    [[ -z "$changes" ]] || fail "$1 有未提交的文件，请先保存改动。"
}

# Never merge, pull, stash, or discard edits when changing the three checkouts.
switch_sources() {
    local target=$1 repo branch previous=() switched=() i=0
    for repo in "${repos[@]}"; do
        branch=$(git -C "$repo" branch --show-current)
        [[ $branch == "$target" ]] && continue
        [[ $branch == main || $branch == dev ]] || fail "$repo 当前不在 main 或 dev，请先手动检查。"
        check_clean "$repo"
        git -C "$repo" show-ref --verify -q "refs/heads/$target" || fail "$repo 没有本地 $target。"
        previous[i]=$branch
        switched[i]=$repo
        i=$((i+1))
    done
    local count=$i
    for ((i=0; i<count; i++)); do
        if ! git -C "${switched[i]}" switch --quiet --no-guess --no-overwrite-ignore "$target"; then
            while (( i > 0 )); do
                i=$((i-1))
                git -C "${switched[i]}" switch --quiet --no-guess --no-overwrite-ignore "${previous[i]}" ||
                    echo "请核对 ${switched[i]} 的分支。" >&2
            done
            show_status
            fail "切换未完成，已尝试恢复原分支。"
        fi
    done
    show_status
    echo "仅切换源码，已安装的应用保持不变。"
}

sync_dev() {
    local repo remote ref=refs/heads/dev revisions=() i=0 remote_head
    for repo in "${repos[@]}"; do
        [[ $(git -C "$repo" branch --show-current) == dev ]] || fail "$repo 不在 dev。"
        check_clean "$repo"
        revisions[i]=$(git -C "$repo" rev-parse "$ref")
        for remote in origin gitee; do
            git -C "$repo" push --dry-run --no-follow-tags "$remote" "${revisions[i]}:$ref"
        done
        i=$((i+1))
    done
    # Both hosts get the same snapshot even if another process commits during the push.
    i=0
    for repo in "${repos[@]}"; do
        for remote in origin gitee; do
            git -C "$repo" push --no-follow-tags "$remote" "${revisions[i]}:$ref"
            remote_head=$(git -C "$repo" ls-remote --exit-code "$remote" "$ref")
            [[ ${remote_head%%[[:space:]]*} == "${revisions[i]}" ]] || fail "$repo 的 $remote/dev 已变化，请核对。"
        done
        git -C "$repo" branch --set-upstream-to=origin/dev dev
        [[ $(git -C "$repo" rev-parse "$ref") == "${revisions[i]}" ]] || fail "$repo 有新的本地提交，请再次同步。"
        i=$((i+1))
    done
}

preview_release() {
    local repo tag version image
    case "$1" in
        perf) repo=XPinPerfTest ;;
        charge) repo=XPinChargeTest ;;
        *) fail "用法：git xpin preview perf|charge" ;;
    esac
    tag=$(git -C "$repo" describe --exact-match --tags --match 'v[0-9]*' main) ||
        fail "$repo 的 main 尚未对应正式标签。"
    [[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "无法识别正式版本 $tag。"
    version=${tag#v}
    image="$repo/dist/$repo-$version-$(uname -m).dmg"
    [[ -f "$image" ]] || fail "找不到本地正式版 $image，请下载该版本的完整发布文件。"
    (cd "$repo" && ./scripts/publish-gitee.sh "$version" --arch "$(uname -m)" --check)
    echo "请先结束测试并退出该应用，然后在磁盘映像中双击试用。不要拖到「应用程序」覆盖开发版。"
    open "$image"
}

if (( $# > 1 )) && [[ $1 != preview || $# != 2 ]]; then fail "参数有误，请运行 git xpin status 查看当前分支。"; fi
case "${1:-status}" in
    setup)
        alias_value='!../XPinCore/.git/xpin'
        for repo in "${repos[@]}"; do
            existing=$(git -C "$repo" config --get alias.xpin || true)
            [[ -z $existing || $existing == "$alias_value" ]] || fail "$repo 已有其他 git xpin 命令。"
        done
        [[ -d XPinCore/.git && -f XPinCore/xpin.sh && $(git -C XPinCore branch --show-current) == dev ]] ||
            fail "请在 XPinCore 的 dev 主工作区安装。"
        if [[ -e XPinCore/.git/xpin || -L XPinCore/.git/xpin ]]; then
            [[ ! -L XPinCore/.git/xpin && $(git -C XPinCore config --local --get alias.xpin) == "$alias_value" ]] ||
                fail "已有其他 XPinCore/.git/xpin 文件，已保留。"
        fi
        install -m 755 XPinCore/xpin.sh XPinCore/.git/xpin
        for repo in "${repos[@]}"; do
            git -C "$repo" config --local alias.xpin "$alias_value"
        done
        show_status ;;
    status) show_status ;;
    dev|main) switch_sources "$1" ;;
    sync) sync_dev ;;
    install)
        [[ $(git -C XPinCore branch --show-current) == dev ]] || fail "请先运行 git xpin dev。"
        ./XPinCore/update-dev.sh ;;
    preview) preview_release "${2:-}" ;;
    *) fail "用法：git xpin status|dev|main|install|preview perf|preview charge|sync" ;;
esac
