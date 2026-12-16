#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
fresh_icon() {
  [[ -s "$1" && "$1" -nt assets/printer.svg && "$1" -nt scripts/Icon.swift && "$1" -nt "$0" ]]
}
if fresh_icon .build/TP85Tool.icns && fresh_icon .build/TP85Tool.ico; then exit 0; fi
stage="$(mktemp -d "$PWD/.build/icons.XXXXXX")"
trap 'rm -rf -- "$stage"' EXIT
trap 'exit 1' HUP INT TERM
out="$stage/TP85Tool.iconset"
mkdir -p "$out"
xcrun swiftc -swift-version 5 -module-cache-path .build/modules scripts/Icon.swift -o "$stage/icon"
"$stage/icon" assets/printer.svg "$out"
iconutil -c icns "$out" -o "$stage/TP85Tool.icns"
# ICO entries can contain the same PNGs as the macOS icon set.
/usr/bin/python3 - "$out" <<'PY'
from pathlib import Path
import struct
import sys
icons = [(16, '16x16'), (32, '32x32'), (64, '32x32@2x'), (128, '128x128'), (256, '256x256')]
directory = bytearray(struct.pack('<HHH', 0, 1, len(icons)))
data = bytearray()
for size, name in icons:
    png = (Path(sys.argv[1]) / ('icon_' + name + '.png')).read_bytes()
    offset = 6 + 16 * len(icons) + len(data)
    directory.extend(struct.pack('<BBBBHHII', size % 256, size % 256, 0, 0, 1, 32, len(png), offset))
    data.extend(png)
(Path(sys.argv[1]).parent / 'TP85Tool.ico').write_bytes(directory + data)
PY
mv "$stage/TP85Tool.icns" .build/TP85Tool.icns
mv "$stage/TP85Tool.ico" .build/TP85Tool.ico
