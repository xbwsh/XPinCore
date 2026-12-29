#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
./spm.sh build --product XPinCore
core_bin="$PWD/.build/debug"
xcrun swiftc -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macosx13.0" \
    -I "$PWD/Sources/C200USB" -I "$core_bin" -I "$core_bin/Modules" "$core_bin/libXPinCore.a" \
    Integration/Background.swift -o "$work/BackgroundProbe"
"$work/BackgroundProbe"
