# Sourced from each client root. Keep build products local to that client.
core_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
core_options=(--scratch-path "$PWD/.build/xpin-core" --configuration release)
"$core_dir/spm.sh" build "${core_options[@]}" --product XPinCore
core_bin="$PWD/.build/xpin-core/release"
# Swift Build puts modules beside the archive, older SwiftPM under Modules/.
core_flags=(-I "$core_dir/Sources/C200USB" -I "$core_bin" -I "$core_bin/Modules" "$core_bin/libXPinCore.a")
