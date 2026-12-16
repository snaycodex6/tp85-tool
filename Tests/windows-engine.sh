#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out=Tests/Windows/bin/Release/net10.0
require_release_build() {
  echo "Moteur de test Windows Release absent ou périmé. Lancez dotnet build Tests/Windows/Tests.csproj -c Release" >&2
  exit 1
}
[[ -f "$out/Tests.build-stamp" ]] || require_release_build
for file in Tests.dll Tests.deps.json Tests.runtimeconfig.json; do
  [[ -s "$out/$file" ]] || require_release_build
done
# A deterministic build may leave the DLL timestamp unchanged.
for source in Tests/Windows/Tests.csproj Tests/Windows/*.cs Windows/Core/*.cs Windows/ComputerWifi.cs Windows/Usb.cs; do
  [[ -f "$source" && ! "$source" -nt "$out/Tests.build-stamp" ]] || require_release_build
done
exec dotnet "$out/Tests.dll" "$@"
