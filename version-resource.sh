#!/bin/bash
# Capture the core checkout, never the client repository or a parent checkout.
set -euo pipefail
core=$(cd "$(dirname "$0")" && pwd)
output="$1/Contents/Resources/XPinCoreVersion.plist"
mkdir -p "$(dirname "$output")"
version="未知"
revision="未知"
if [[ -e "$core/.git" ]] && revision_id=$(git -C "$core" rev-parse --short=10 HEAD 2>/dev/null); then
    revision="$revision_id"
    tag=$(git -C "$core" describe --tags --abbrev=0 --match 'v[0-9]*' HEAD 2>/dev/null || true)
    if [[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        version="$tag"
        if [[ $(git -C "$core" rev-list --count "$tag..HEAD") != 0 ]]; then
            version="$version-dev"
        fi
    else
        version="未标记"
    fi
    if [[ -n $(git -C "$core" status --porcelain --untracked-files=normal) ]]; then
        if [[ "$version" == v* && "$version" != *-dev ]]; then version="$version-dev"; fi
        revision="${revision}（含本地修改）"
    fi
fi
# Show the target version without presenting a development checkout as a release.
target="v$(cat "$core/VERSION")"
if [[ "$version" != "$target" ]]; then version="$target-dev"; fi
/usr/bin/plutil -create xml1 "$output"
/usr/bin/plutil -insert Version -string "$version" "$output"
/usr/bin/plutil -insert Revision -string "$revision" "$output"
