#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
./build-host.sh
open "../../.build/C200Pro/Shared/XPin Thermal.app"
