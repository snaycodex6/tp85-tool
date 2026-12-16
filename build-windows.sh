#!/bin/bash
# Cross-publish a self-contained GUI executable from this Mac.
set -euo pipefail
cd "$(dirname "$0")"
[[ "$(uname -s)" == Darwin ]] || { echo "Lancez la compilation Windows depuis le Mac." >&2; exit 1; }
./scripts/icons.sh
version="$(plutil -extract CFBundleShortVersionString raw Sources/Info.plist)"
build="$(plutil -extract CFBundleVersion raw Sources/Info.plist)"
dotnet restore Windows/TP85Tool.csproj --locked-mode --source https://api.nuget.org/v3/index.json
dotnet publish Windows/TP85Tool.csproj --configuration Release --runtime win-x64 \
  --self-contained true --no-restore --disable-build-servers -warnaserror \
  -p:Version="$version" -p:FileVersion="$version.$build" -o "$PWD/.build/windows"
file .build/windows/TP85Tool.exe
printf 'TP85 Tool %s pour Windows x64 est dans .build/windows/.\n' "$version"
