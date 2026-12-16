#!/bin/bash
# Run after ./build.sh --universal. Use the same libusb binary as the release.
set -euo pipefail
cd "$(dirname "$0")/.."
export USB_ROOT="$PWD/.build/usb-universal"
./scripts/test.sh
/usr/bin/python3 -B Tests/cli.py
/usr/bin/python3 -B Tests/release.py
dotnet build Tests/Windows/Tests.csproj -c Release --disable-build-servers -warnaserror
Tests/windows-engine.sh
/usr/bin/python3 -B Tests/network.py
TP85_TEST_BINARY="$PWD/Tests/windows-engine.sh" /usr/bin/python3 -B Tests/network.py
./scripts/check-window.sh
.build/Check.app/Contents/MacOS/TP85Tool --offline
if [[ ! -d node_modules/playwright-core ]]; then npm ci --ignore-scripts --no-fund --no-audit; fi
if [[ -z "${CHROMIUM:-}" && -x "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" ]]; then
  export CHROMIUM="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
fi
node Tests/ui.cjs
node Tests/ui.cjs --windows
