#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
if [[ -s .build/TP85Tool.icns && -s .build/TP85Tool.ico &&
      .build/TP85Tool.icns -nt assets/printer.svg && .build/TP85Tool.icns -nt scripts/Icon.swift &&
      .build/TP85Tool.icns -nt "$0" ]]; then exit 0; fi
out=.build/TP85Tool.iconset
mkdir -p "$out"
xcrun swiftc -swift-version 5 -module-cache-path .build/modules scripts/Icon.swift -o .build/icon
.build/icon assets/printer.svg "$out"
iconutil -c icns "$out" -o .build/TP85Tool.icns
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
Path('.build/TP85Tool.ico').write_bytes(directory + data)
PY
