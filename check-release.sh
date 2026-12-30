#!/bin/bash
# Run before building, signing or publishing a client release. No network access.
set -euo pipefail
client=${1:?需要应用仓库路径}
core=$(cd "$(dirname "$0")" && pwd -P)
fail() { echo "正式版检查失败：$*" >&2; exit 1; }

[[ $(git -C "$client" branch --show-current) == main ]] ||
    fail "只允许在 main 构建、打包或发布正式版。日常开发请使用 ./scripts/build-app.sh --sync-dev。"
for repo in "$client" "$core"; do
    changes=$(git -C "$repo" status --porcelain --untracked-files=normal)
    [[ -z "$changes" ]] || fail "$(basename "$repo") 有未提交的文件。"
done
tag="v$(cat "$core/VERSION")"
[[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "XPinCore 版本格式有误。"
[[ $(git -C "$core" branch --show-current) != dev &&
   $(git -C "$core" rev-parse HEAD) == "$(git -C "$core" rev-parse --verify "refs/tags/$tag^{commit}")" ]] ||
    fail "请切换到对应的 XPinCore 正式标签 $tag。"

head=$(git -C "$client" rev-parse HEAD)
case "${2:---build}" in
    --build) ;;
    --package)
        bundle=${3:?需要应用路径}
        [[ $(plutil -extract XPinSourceRevision raw "$bundle/Contents/Info.plist") == "$head" ]] ||
            fail "应用与当前 main 提交不一致，请重新构建。"
        [[ $(plutil -extract Revision raw "$bundle/Contents/Resources/XPinCoreVersion.plist") == "$(git -C "$core" rev-parse --short=10 HEAD)" ]] ||
            fail "应用内的核心提交与当前 XPinCore 不一致，请重新构建。"
        ;;
    --publish)
        version=${3#v}
        [[ "$version" =~ ^[0-9]+(\.[0-9]+){1,3}$ &&
           "$head" == "$(git -C "$client" rev-parse --verify "refs/tags/v$version^{commit}")" ]] ||
            fail "发布标签必须指向当前 main 提交。"
        ;;
    *) fail "未知操作 $2" ;;
esac
