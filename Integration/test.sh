#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
root=$PWD
xcrun swiftc XPinPerfTest/Tests/Fixtures/hdc.swift -o "$work/hdc"
install -m755 XPinPerfTest/Tests/Fixtures/adb "$work/adb"
for n in XPinPerfTest XPinChargeTest; do
    (
    cd "$n"
    if [[ $n == XPinChargeTest ]]; then
        source scripts/env.sh
        sources=(Sources/XPinChargeTest/{Models,Services,Sources}/*.swift)
    else
        sources=(Sources/XPinPerfTest/{ADB,ChartScale,ChartTimeLabel,DeviceCenter,RecordingStore,RecordingTimeline,Export,FPSLayer,HDC,HarmonySampler,IOSBridge,MetricSeries,Monitor,Sampler,WirelessHistory,WirelessADBServer}.swift)
    fi
    source ../XPinCore/link.sh
    xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macosx13.0" -module-cache-path "$PWD/.build/module-cache" \
        "${core_flags[@]}" "${sources[@]}" Sources/"$n"/{Updater,UpdateTransaction,AppSettings,Subprocess}.swift \
        "$root/XPinCore/Integration/Client.swift" -o "$work/$n"
    )
done
cd "$work"
for owner in XPinPerfTest XPinChargeTest; do
    other=XPinChargeTest
    if [[ "$owner" == "$other" ]]; then other=XPinPerfTest; fi
    mkdir "$owner-run"
    (
    cd "$owner-run"
    cp ../hdc ../adb .
    touch no-usb
    "../$owner" owner &
    pid=$!
    "../$other" reader
    wait "$pid"
    test -e wifi
    ! grep -q -- '-remove' hdc-calls || exit 1
    test "$(grep -c private-start calls)" = 2
    test "$(grep -c private-stop calls)" = 2
    echo "PASS $owner exit preserved $other HDC and ADB"
    )
done
