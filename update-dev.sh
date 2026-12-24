#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
for app in XPinPerfTest XPinChargeTest; do
    "./$app/scripts/build-app.sh" --dev
done
