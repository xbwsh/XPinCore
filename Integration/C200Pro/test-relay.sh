#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
build="../../.build/C200Pro"
kit="../../Sources/XPinCore/Thermal"
mkdir -p "$build/cache"
work=$(mktemp -d /private/tmp/xpt.XXXXXXXX)
trap 'rm -rf "$work"' EXIT
xcrun swiftc -O -warnings-as-errors -swift-version 5 -target "$(uname -m)-apple-macosx13.0" \
    -module-cache-path "$build/cache" "$kit/Temperature.swift" "$kit/Recording.swift" \
    "$kit/ThermalRelay.swift" RelayTests.swift -o "$work/source"
for name in left right denied; do
    install -m 755 "$work/source" "$work/$name"
    codesign --force --sign - --identifier "local.xpin.fixture.$name" "$work/$name"
done
"$work/left" "$work" left 48 &
primary=$!
for i in {1..100}; do
    [[ ! -f "$work/ready" ]] || break
    sleep 0.04
done
[[ -f "$work/ready" ]] || { wait "$primary"; exit 1; }
"$work/right" "$work" right 58 &
client=$!
"$work/denied" "$work" denied 1
wait "$primary"
wait "$client"
test ! -e "$work/xpin-c200-v1/camera.sock"
printf '%s\n' 'PASS 本机共享、切换采集端、释放套接字'
