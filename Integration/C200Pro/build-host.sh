#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
case "${1:-}" in
    ""|--dev) ;;
    *) echo "用法：$0 [--dev]" >&2; exit 1 ;;
esac
build="../../.build/C200Pro"
kit="../../Sources/XPinCore/Thermal"
usb="../../Sources/C200USB"
app="$build/Shared/XPin Thermal.app"
sources=("$kit/Temperature.swift" "$kit/Recording.swift" "$kit/Reader.swift" "$kit/ThermalRelay.swift" "$kit/Image.swift" "$kit/Selection.swift" "$kit/ThermalZones.swift" "$kit/ThermalBrand.swift" "$kit/Movie.swift"
         HostModel.swift "$kit/FieldView.swift" "$kit/ThermalRegionEditor.swift"
         "$kit/../Style.swift" "$kit/../LiquidGlass.swift" HostView.swift ThermalApp.swift)
mkdir -p "$build/cache"
bin="$app/Contents/MacOS/XPinThermal"
rebuild=false
for source in "${sources[@]}" "$usb/Probe.h" "$usb/module.modulemap" build-host.sh Host.plist Icon.swift; do
    if [[ ! -x "$bin" || "$source" -nt "$bin" ]]; then rebuild=true; fi
done
if "$rebuild"; then
    mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$build/AppIcon.iconset"
    plutil -lint Host.plist
    install -m 644 Host.plist "$app/Contents/Info.plist"
    xcrun swiftc -parse-as-library -module-cache-path "$build/cache" "$kit/ThermalBrand.swift" Icon.swift -o "$build/build-icon"
    "$build/build-icon" "$build/AppIcon.iconset"
    iconutil -c icns "$build/AppIcon.iconset" -o "$app/Contents/Resources/AppIcon.icns"
    xcrun swiftc -O -swift-version 5 -target "$(uname -m)-apple-macosx13.0" \
        -module-cache-path "$build/cache" -I "$usb" \
        "${sources[@]}" -o "$bin"
    codesign --force --sign - "$app"
fi
codesign --verify --strict "$app"
if [[ "${1:-}" == --dev ]]; then
    xcrun swift ../../install-dev.swift "$app"
fi
printf '%s\n' "$PWD/$app"
