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
mkdir -p .build
STAGE="$(mktemp -d "$PWD/.build/package.XXXXXX")"
TARGET='TP85 Tool.app'
installed=false
cleanup_package() {
  if [[ "$installed" == false && -e "$STAGE/Previous" ]]; then
    if [[ -e "$TARGET" || -L "$TARGET" ]] || ! mv "$STAGE/Previous" "$TARGET"; then
      printf 'Ancienne application préservée dans %s/Previous\n' "$STAGE" >&2
      return 1
    fi
  fi
  rm -rf -- "$STAGE"
}
trap cleanup_package EXIT
trap 'exit 1' HUP INT TERM
APP="$STAGE/$TARGET"
C="$APP/Contents"
mkdir -p "$C"/{Resources,Frameworks,MacOS}
cp Sources/Info.plist "$C/Info.plist"
/usr/libexec/PlistBuddy -c "Set :LSMinimumSystemVersion $MIN_OS" "$C/Info.plist"
cp assets/updates.txt tp85ui.html "$C/Resources/"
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
if [[ -e "$TARGET" || -L "$TARGET" ]]; then
  # Only discard a previous, intact TP85 build. Leave unrelated files alone.
  if [[ -L "$TARGET" || ! -d "$TARGET" ||
        "$(plutil -extract CFBundleIdentifier raw "$TARGET/Contents/Info.plist")" != local.tp85tool ]] ||
        ! codesign --verify --deep --strict "$TARGET"; then
    printf 'Application existante modifiée ou inconnue, remplacement annulé.\n' >&2
    exit 1
  fi
  mv "$TARGET" "$STAGE/Previous"
fi
mv "$APP" "$TARGET"
installed=true
printf 'TP85 Tool prêt pour %s, macOS %s ou version ultérieure.\n' "${archs[*]}" "$MIN_OS"
