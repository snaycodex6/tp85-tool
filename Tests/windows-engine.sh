#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
exec dotnet Tests/Windows/bin/Release/net10.0/Tests.dll "$@"
