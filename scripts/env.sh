# shellcheck shell=bash
# shellcheck disable=SC2034
# Arrays used by the build and test scripts, with the project as the working directory.
USB_ROOT="${USB_ROOT:-$(brew --prefix libusb)}"
USB_NAME=libusb-1.0.0.dylib
USB_LIB="$USB_ROOT/lib/$USB_NAME"
if [[ ! -f "$USB_LIB" || ! -e "$USB_ROOT/include/libusb-1.0/libusb.h" ]]; then
  echo 'libusb introuvable. Pour compiler, utilisez brew install libusb.' >&2
  exit 1
fi
# Do not advertise a macOS version older than the bundled library.
MIN_OS="$(xcrun vtool -show-build "$USB_LIB" | awk '/minos/{print $2}' | sort -Vr | head -1)"
if [[ -z "$MIN_OS" || "${MIN_OS%%.*}" -lt 13 ]]; then MIN_OS=13.0; fi
mkdir -p .build
SWIFT=(xcrun swiftc -swift-version 5 -module-cache-path .build/modules -debug-prefix-map "$PWD=.")
SWIFTC=("${SWIFT[@]}" -target "$(uname -m)-apple-macos$MIN_OS")
CORE=(Sources/Updates.swift Sources/Protocol.swift Sources/USB.swift Sources/Network.swift Sources/WiFi.swift Sources/Save.swift Sources/Service.swift Sources/ComputerWiFi.swift)
BRIDGE=(-import-objc-header Sources/Bridging.h -Xcc "-I$USB_ROOT/include")
