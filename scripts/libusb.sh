#!/bin/bash
# Build the same redistributable USB library for both Mac architectures.
set -euo pipefail
cd "$(dirname "$0")/.."
version=1.0.30
sha=fea36f34f9156400209595e300840767ab1a385ede1dc7ee893015aea9c6dbaf
archive="libusb-$version.tar.bz2"
source="$PWD/.build/downloads/$archive"
dest="$PWD/.build/usb-universal"
name=libusb-1.0.0.dylib
minimum="$(plutil -extract LSMinimumSystemVersion raw Sources/Info.plist)"
mkdir -p .build/downloads "$dest/lib" "$dest/include/libusb-1.0"
if [[ ! -f "$source" ]]; then
  curl -fsSL --retry 3 "https://github.com/libusb/libusb/releases/download/v$version/$archive" -o "$source.part"
  mv "$source.part" "$source"
fi
printf '%s  %s\n' "$sha" "$source" | shasum -a 256 --check
stamp="$sha/$minimum/$(xcrun --show-sdk-version)"
if [[ -f "$dest/stamp" && "$(cat "$dest/stamp")" == "$stamp" && "$dest/stamp" -nt "$0" &&
      -f "$dest/lib/$name" && -f "$dest/COPYING" && -f "$dest/include/libusb-1.0/libusb.h" ]] &&
      cmp -s "$source" "$dest/libusb-source.tar.bz2"; then
  exit 0
fi
stage="$(mktemp -d "$PWD/.build/usb.XXXXXX")"
trap 'rm -rf -- "$stage"' EXIT
trap 'exit 1' HUP INT TERM
tar -xjf "$source" -C "$stage"
src="$stage/libusb-$version"
# The Darwin backend uses the same 64-bit configuration on Intel and Apple Silicon.
(
  cd "$src"
  export MACOSX_DEPLOYMENT_TARGET="$minimum"
  export CFLAGS="-O2 -g0 -Werror=unguarded-availability-new -arch arm64 -arch x86_64"
  export LDFLAGS="-arch arm64 -arch x86_64"
  # The host SDK can expose pipe2 even though macOS 13 has no such symbol.
  export ac_cv_func_pipe2=no lt_cv_sys_max_cmd_len=65536
  ./configure --quiet --disable-static --disable-dependency-tracking --prefix=/usr/local
  make -s -j4 -C libusb
)
library="$src/libusb/.libs/$name"
for cpu in arm64 x86_64; do xcrun lipo "$library" -verify_arch "$cpu"; done
# Invalidate the cache before publishing any component. Only the final
# rename marks the complete, signed library as reusable.
if [[ -e "$dest/stamp" ]]; then mv "$dest/stamp" "$stage/old-stamp"; fi
cp "$library" "$dest/lib/$name"
install_name_tool -id "@rpath/$name" "$dest/lib/$name"
codesign --force --sign - --timestamp=none "$dest/lib/$name"
cp "$src/libusb/libusb.h" "$dest/include/libusb-1.0/"
cp "$src/COPYING" "$dest/"
cp "$source" "$dest/libusb-source.tar.bz2"
printf '%s\n' "$stamp" > "$stage/stamp"
mv "$stage/stamp" "$dest/stamp"
