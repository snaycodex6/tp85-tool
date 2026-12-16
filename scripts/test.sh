#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/env.sh
"${SWIFTC[@]}" "${BRIDGE[@]}" "${CORE[@]}" Tests/ComputerWiFiTests.swift Tests/Transport.swift Tests/main.swift "$USB_LIB" \
  -Xlinker -rpath -Xlinker "$USB_ROOT/lib" -o .build/tests
.build/tests
