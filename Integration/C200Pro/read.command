#!/bin/bash
set -euo pipefail
origin="$PWD"
cd "$(dirname "$0")"
build="../../.build/C200Pro"
kit="../../Sources/XPinCore/Thermal"
usb="../../Sources/C200USB"
mkdir -p "$build"
bin="$PWD/$build/c200-temperature"
for source in "$kit/Temperature.swift" "$kit/Recording.swift" "$kit/Image.swift" "$kit/Selection.swift" "$kit/ThermalZones.swift" "$kit/ThermalBrand.swift" "$kit/Movie.swift" "$kit/Reader.swift" "$kit/ThermalRelay.swift" Command.swift "$usb/Probe.h" "$usb/module.modulemap" Camera.plist read.command; do
    if [[ ! -x "$bin" || "$source" -nt "$bin" ]]; then
        xcrun swiftc -O -swift-version 5 -target "$(uname -m)-apple-macosx13.0" \
            -module-cache-path "$build/cache" -I "$usb" \
            "$kit/Temperature.swift" "$kit/Recording.swift" "$kit/Image.swift" "$kit/Selection.swift" "$kit/ThermalZones.swift" "$kit/ThermalBrand.swift" "$kit/Movie.swift" "$kit/Reader.swift" "$kit/ThermalRelay.swift" Command.swift -Xlinker -sectcreate -Xlinker __TEXT \
            -Xlinker __info_plist -Xlinker Camera.plist -o "$bin"
        break
    fi
done
cd "$origin"
exec "$bin" "$@"
