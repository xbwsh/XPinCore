#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
build="../../.build/C200Pro"
kit="../../Sources/XPinCore/Thermal"
usb="../../Sources/C200USB"
mkdir -p "$build/cache"
flags=(-O -warnings-as-errors -swift-version 5 -target "$(uname -m)-apple-macosx13.0" -module-cache-path "$build/cache")
files=("$kit/Temperature.swift" "$kit/Recording.swift" "$kit/Image.swift" "$kit/Selection.swift" "$kit/ThermalZones.swift")
xcrun swiftc "${flags[@]}" "$kit/Temperature.swift" DecoderTests.swift -o "$build/decoder-tests"
"$build/decoder-tests"
xcrun swiftc "${flags[@]}" "${files[@]}" RecordingTests.swift -o "$build/recording-tests"
"$build/recording-tests" "${1:-}"
if [[ "${1:-}" == "--host" ]]; then
    shift
    xcrun swiftc "${flags[@]}" "${files[@]}" "$kit/ThermalBrand.swift" "$kit/Movie.swift" HostModel.swift HostTests.swift -o "$build/host-tests"
    "$build/host-tests" "$@"
fi
