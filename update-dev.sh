#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
for repo in XPinCore XPinPerfTest XPinChargeTest; do
    if [[ $(git -C "$repo" branch --show-current) != dev ]]; then
        echo "$repo 未切换到 dev，请先运行 git xpin dev。" >&2
        exit 1
    fi
done
for app in XPinPerfTest XPinChargeTest; do
    "./$app/scripts/build-app.sh" --sync-dev
done
