#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
xcrun swiftc install-dev.swift -o "$work/install"
mkdir "$work/Applications"
for name in XPinPerfTest XPinChargeTest; do
    src="../$name/dist/$name.app"
    dst="$work/Applications/$name.app"
    "$work/install" "$src" "$work/Applications"
    touch "$dst/obsolete"
    "$work/install" "$src" "$work/Applications"
    diff -qr "$src" "$dst"
    ditto "$src" "$work/$name.app"
    echo invalid >> "$work/$name.app/Contents/MacOS/$name"
    if "$work/install" "$work/$name.app" "$work/Applications"; then exit 1; fi
    diff -qr "$src" "$dst"
    plutil -replace XPinBuildChannel -string release "$dst/Contents/Info.plist"
    if "$work/install" "$src" "$work/Applications"; then exit 1; fi
    [[ $(plutil -extract XPinBuildChannel raw "$dst/Contents/Info.plist") == release ]]
    plutil -replace XPinBuildChannel -string development "$dst/Contents/Info.plist"
    plutil -replace CFBundleIdentifier -string test.other "$dst/Contents/Info.plist"
    if "$work/install" "$src" "$work/Applications"; then exit 1; fi
    [[ $(plutil -extract CFBundleIdentifier raw "$dst/Contents/Info.plist") == test.other ]]
done
echo "开发版首次安装、替换和覆盖保护检查通过"
