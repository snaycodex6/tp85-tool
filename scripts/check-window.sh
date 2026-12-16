#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/env.sh
C=".build/Check.app/Contents"
mkdir -p "$C"/{Resources,MacOS,Frameworks}
cp 'TP85 Tool.app/Contents/Info.plist' "$C/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier local.tp85tool.check' "$C/Info.plist"
cp "TP85 Tool.app/Contents/Frameworks/$USB_NAME" "$C/Frameworks/"
cp tp85ui.html "$C/Resources/"
cp -R assets "$C/Resources/"
"${SWIFTC[@]}" -D TP85_WINDOW_CHECK "${BRIDGE[@]}" "${CORE[@]}" Tests/Window.swift Sources/main.swift \
  "$C/Frameworks/$USB_NAME" -Xlinker -rpath -Xlinker '@executable_path/../Frameworks' -o "$C/MacOS/TP85Tool"
codesign --force --sign - --timestamp=none .build/Check.app
