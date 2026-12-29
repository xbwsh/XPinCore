#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
if [[ -z "${core_bin:-}" ]]; then
    ./spm.sh build --product XPinCore
    core_bin="$PWD/.build/debug"
fi
xcrun swiftc -parse-as-library -target "$(uname -m)-apple-macosx13.0" -I "$PWD/Sources/C200USB" -I "$core_bin" -I "$core_bin/Modules" "$core_bin/libXPinCore.a" Integration/LAN.swift -o "$work/client"
cd "$work"
key=$(uuidgen)
./client "$key" performance &
pid=$!
status=0
./client "$key" charge || status=1
wait "$pid" || status=1
exit "$status"
