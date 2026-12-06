#!/bin/bash
# Builds the boot copy, then the mod (embedding the boot copy), then packages dist/macdisplay_<version>.zip.
set -euo pipefail
cd "$(dirname "$0")"
DOTNET="${DOTNET:-$HOME/.dotnet/dotnet}"
# DEBUG_AIDS=1 ./build.sh includes the test aids (front-buffer captures, scripted mode runs). Never release that build.
AIDS="-p:DebugAids=${DEBUG_AIDS:-0}"
VERSION=$(python3 -c "import json;print(json.load(open('modinfo.json'))['version'])")
"$DOTNET" build boot/MacDisplay.Boot.csproj -c Release -o boot/bin -p:Version="$VERSION" $AIDS -nologo -v q
"$DOTNET" build MacDisplay.csproj -c Release -o bin -p:Version="$VERSION" $AIDS -nologo -v q
mkdir -p dist
rm -f "dist/macdisplay_$VERSION.zip"
zip -j -q "dist/macdisplay_$VERSION.zip" modinfo.json bin/MacDisplay.dll art/modicon.png
echo "Built dist/macdisplay_$VERSION.zip${DEBUG_AIDS:+ (WITH DEBUG AIDS, not for release)}"
