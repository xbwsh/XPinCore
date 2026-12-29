#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
xcrun swiftc install-dev.swift -o "$work/install"
mkdir "$work/Applications"
for name in XPinPerfTest XPinChargeTest; do
    label="XPin ${name#XPin}"
    src="../$name/.build/Local.noindex/$label.app"
    if [[ ! -d "$src" ]]; then src="../$name/dist/$name.app"; fi
    dst="$work/Applications/$label.app"
    legacy="$work/Applications/$name.app"
    "$work/install" "$src" "$work/Applications"
    [[ $(plutil -extract CFBundleName raw "$dst/Contents/Info.plist") == "$label" ]]
    [[ $(plutil -extract CFBundleDisplayName raw "$dst/Contents/Info.plist") == "$label" ]]
    [[ $(plutil -extract CFBundleExecutable raw "$dst/Contents/Info.plist") == "$name" ]]
    touch "$dst/obsolete"
    "$work/install" "$src" "$work/Applications"
    diff -qr "$src" "$dst"
    # A failed verification must leave the original path untouched.
    mv "$dst" "$legacy"
    ditto "$src" "$work/$name.app"
    echo invalid >> "$work/$name.app/Contents/MacOS/$name"
    if "$work/install" "$work/$name.app" "$work/Applications"; then exit 1; fi
    [[ ! -e "$dst" ]]
    diff -qr "$src" "$legacy"
    plutil -replace XPinBuildChannel -string release "$legacy/Contents/Info.plist"
    if "$work/install" "$src" "$work/Applications"; then exit 1; fi
    [[ ! -e "$dst" && -d "$legacy" ]]
    plutil -replace XPinBuildChannel -string development "$legacy/Contents/Info.plist"
    plutil -replace CFBundleName -string "$name" "$legacy/Contents/Info.plist"
    "$work/install" "$src" "$work/Applications"
    [[ ! -e "$legacy" ]]
    diff -qr "$src" "$dst"
    # Refuse to choose between two existing apps.
    ditto "$src" "$legacy"
    if "$work/install" "$src" "$work/Applications"; then exit 1; fi
    diff -qr "$src" "$legacy"
    diff -qr "$src" "$dst"
    mv "$legacy" "$work/$name-preserved.app"
    plutil -replace XPinBuildChannel -string release "$dst/Contents/Info.plist"
    if "$work/install" "$src" "$work/Applications"; then exit 1; fi
    [[ $(plutil -extract XPinBuildChannel raw "$dst/Contents/Info.plist") == release ]]
    plutil -replace XPinBuildChannel -string development "$dst/Contents/Info.plist"
    plutil -replace CFBundleIdentifier -string test.other "$dst/Contents/Info.plist"
    if "$work/install" "$src" "$work/Applications"; then exit 1; fi
    [[ $(plutil -extract CFBundleIdentifier raw "$dst/Contents/Info.plist") == test.other ]]
done
thermal=".build/C200Pro/Shared/XPin Thermal.app"
if [[ -d "$thermal" ]]; then
    "$work/install" "$thermal" "$work/Applications"
    diff -qr "$thermal" "$work/Applications/XPin Thermal.app"
fi
echo "开发版首次安装、更名迁移、替换和覆盖保护检查通过"
