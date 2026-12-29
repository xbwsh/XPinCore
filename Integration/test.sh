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
        sources=(Sources/XPinChargeTest/{Models,Services,Sources}/*.swift Sources/XPinChargeTest/{Updater,UpdateTransaction,AppSettings,Subprocess}.swift)
    else
        source scripts/test-sources.sh
    fi
    source ../XPinCore/link.sh
    xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macosx13.0" -module-cache-path "$PWD/.build/module-cache" \
        "${core_flags[@]}" "${sources[@]}" \
        "$root/XPinCore/Integration/Client.swift" -o "$work/$n"
    )
done
cd "$work"
# Both clients must see the same locks, isolated from other suites using the
# same simulated HDC identity and from the user's running applications.
export CFFIXED_USER_HOME="$work/home"
mkdir -p "$CFFIXED_USER_HOME"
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
    mkdir "$owner-move"
    (
    cd "$owner-move"
    cp ../hdc .
    touch no-usb was-connected
    "../$owner" discover &
    pid=$!
    "../$other" follow
    wait "$pid"
    test -e moved
    ! grep -Eq 'tconn|tmode' hdc-calls || exit 1
    echo "PASS $owner shared new Harmony address with $other, no automatic dial or shared teardown"
    )
done
