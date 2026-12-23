#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
command=$1
shift
args=()
# Some CLT upgrades leave a Swift 5 private interface next to Swift 6's
# public one. Use only the installed public API, without changing the SDK.
arch=$(uname -m)
api="$(xcode-select -p)/usr/lib/swift/pm/ManifestAPI/PackageDescription.swiftmodule/$arch-apple-macos"
if [[ -f $api.private.swiftinterface && -f $api.swiftinterface ]] &&
   grep -q 'Apple Swift version 5\.' "$api.private.swiftinterface" &&
   grep -q 'Apple Swift version 6\.' "$api.swiftinterface"; then
    mkdir -p .build
    temp=$(mktemp -d "$PWD/.build/manifest.XXXXXX")
    trap 'rm -rf "$temp"' EXIT
    xcrun swiftc -frontend -compile-module-from-interface "$api.swiftinterface" \
        -module-name PackageDescription -target "$arch-apple-macosx14.0" \
        -sdk "$(xcrun --show-sdk-path)" -o "$temp/PackageDescription.swiftmodule"
    args=(-Xbuild-tools-swiftc -Xfrontend -Xbuild-tools-swiftc "-swift-module-file=PackageDescription=$temp/PackageDescription.swiftmodule")
fi
# CLT can omit TestingMacros from its resolved plug-in list on a clean build.
testing="$(xcode-select -p)/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib"
if [[ $command == test && -f $testing ]]; then
    args+=(-Xswiftc -load-plugin-library -Xswiftc "$testing")
fi
swift "$command" ${args[@]+"${args[@]}"} "$@"
