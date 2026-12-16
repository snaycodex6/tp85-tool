#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
case "${1:-}" in
  --universal)
    ./scripts/libusb.sh
    USB_ROOT="$PWD/.build/usb-universal"
    archs=(arm64 x86_64)
    ;;
  "") archs=("$(uname -m)") ;;
  *) echo "Usage: ./build.sh [--universal]" >&2; exit 2 ;;
esac
source scripts/env.sh
STAGE="$(mktemp -d "$PWD/.build/package.XXXXXX")"
APP="$STAGE/TP85 Tool.app"
C="$APP/Contents"
mkdir -p "$C"/{Resources,Frameworks,MacOS}
cp Sources/Info.plist "$C/Info.plist"
/usr/libexec/PlistBuddy -c "Set :LSMinimumSystemVersion $MIN_OS" "$C/Info.plist"
cp tp85ui.html "$C/Resources/"
mkdir -p "$C/Resources/assets"
cp assets/{app.js,icons.js,printer.svg,style.css} "$C/Resources/assets/"
cp "$USB_ROOT/COPYING" "$C/Resources/libusb-COPYING.txt"
if [[ -f "$USB_ROOT/libusb-source.tar.bz2" ]]; then
  cp "$USB_ROOT/libusb-source.tar.bz2" "$C/Resources/"
fi
cp "$USB_LIB" "$C/Frameworks/$USB_NAME"
chmod u+w "$C/Frameworks/$USB_NAME"
if codesign --display "$C/Frameworks/$USB_NAME" 2>/dev/null; then
  codesign --remove-signature "$C/Frameworks/$USB_NAME"
fi
install_name_tool -id "@rpath/$USB_NAME" "$C/Frameworks/$USB_NAME"
codesign --force --sign - --timestamp=none "$C/Frameworks/$USB_NAME"
./scripts/icons.sh
cp .build/TP85Tool.icns "$C/Resources/"
binaries=()
for cpu in "${archs[@]}"; do
  binary="$STAGE/TP85Tool-$cpu"
  "${SWIFT[@]}" -target "$cpu-apple-macos$MIN_OS" -O -whole-module-optimization "${BRIDGE[@]}" "${CORE[@]}" Sources/main.swift \
    "$C/Frameworks/$USB_NAME" -Xlinker -rpath -Xlinker '@executable_path/../Frameworks' -o "$binary"
  binaries+=("$binary")
done
xcrun lipo -create "${binaries[@]}" -output "$C/MacOS/TP85Tool"
for cpu in "${archs[@]}"; do xcrun lipo "$C/MacOS/TP85Tool" -verify_arch "$cpu"; done
plutil -lint "$C/Info.plist"
codesign --force --sign - --timestamp=none "$APP"
codesign --verify --deep --strict --verbose "$APP"
printf '%s\n' '{"action":"detect_usb"}' | "$C/MacOS/TP85Tool" --request > /dev/null
if [[ -e 'TP85 Tool.app' ]]; then mv 'TP85 Tool.app' "$STAGE/Previous"; fi
if ! mv "$APP" 'TP85 Tool.app'; then
  if [[ -d "$STAGE/Previous" ]]; then mv "$STAGE/Previous" 'TP85 Tool.app'; fi
  exit 1
fi
printf 'TP85 Tool prêt pour %s, macOS %s ou version ultérieure.\n' "${archs[*]}" "$MIN_OS"
