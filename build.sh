#!/bin/bash
# Builds the boot copy, then the mod (embedding the boot copy), then packages dist/macessentials_<version>.zip.
# VSPath=<Vintage Story.app> picks the game to build against (default: /Applications/Vintage Story.app).
set -euo pipefail
cd "$(dirname "$0")"
DOTNET="${DOTNET:-$HOME/.dotnet/dotnet}"
# DEBUG_AIDS=1 ./build.sh includes the test aids (front-buffer captures, scripted mode runs). Never release that build.
AIDS="-p:DebugAids=${DEBUG_AIDS:-0}"
VERSION=$(python3 -c "import json;print(json.load(open('modinfo.json'))['version'])")
# Metal renderer (experimental): stage libvsmetal.dylib (arm64, macOS 14+) into metal/, ad-hoc signed, with its SHA-256.
# METAL_DYLIB=path overrides; NO_METAL=1 builds without it (the switch then reports that the build has no Metal library).
METAL_DYLIB="${METAL_DYLIB:-vsmetal/build/libvsmetal.dylib}"
mkdir -p metal
if [ "${NO_METAL:-0}" = 1 ]; then rm -f metal/libvsmetal.dylib metal/libvsmetal.sha256
else
  [ -f "$METAL_DYLIB" ] || { echo "no Metal library at $METAL_DYLIB (build it first with vsmetal/build.sh, or NO_METAL=1)" >&2; exit 1; }
  lipo -archs "$METAL_DYLIB" | grep -qx arm64 || { echo "$METAL_DYLIB is not a thin arm64 dylib" >&2; exit 1; }
  cp "$METAL_DYLIB" metal/libvsmetal.dylib.tmp
  codesign --force --sign - --identifier libvsmetal metal/libvsmetal.dylib.tmp 2>/dev/null
  mv metal/libvsmetal.dylib.tmp metal/libvsmetal.dylib
  shasum -a 256 metal/libvsmetal.dylib | cut -d' ' -f1 > metal/libvsmetal.sha256
fi
"$DOTNET" build boot/MacDisplay.Boot.csproj -c Release -o boot/bin -p:Version="$VERSION" $AIDS -nologo -v q
"$DOTNET" build MacDisplay.csproj -c Release -o bin -p:Version="$VERSION" $AIDS -nologo -v q
OUT=dist; [ "${DEBUG_AIDS:-0}" = 1 ] && OUT=dist/debug  # test builds never overwrite the release zip
mkdir -p "$OUT"
rm -f "$OUT/macessentials_$VERSION.zip"
# licences: the mod's, the notices, and the full texts of the linked libraries
{ cat LICENSE; printf '\n\n'; cat THIRD-PARTY-NOTICES.md; for l in vsmetal/third_party/licenses/*.txt; do printf '\n\n==== %s ====\n\n' "$(basename "$l")"; cat "$l"; done; } > bin/THIRD-PARTY-NOTICES.txt
# fixed dates and order, so the same source gives the same zip
STAGE=$(mktemp -d); cp modinfo.json bin/MacDisplay.dll art/modicon.png bin/THIRD-PARTY-NOTICES.txt "$STAGE/"; chmod 644 "$STAGE"/*; TZ=UTC touch -t 202601010000 "$STAGE"/*
(cd "$STAGE" && TZ=UTC zip -X -q out.zip modinfo.json MacDisplay.dll modicon.png THIRD-PARTY-NOTICES.txt); mv "$STAGE/out.zip" "$OUT/macessentials_$VERSION.zip"
if [ "$OUT" = dist/debug ]; then cp boot/bin/MacDisplay.Boot.dll "$OUT/"
else mkdir -p dist/release-boot; cp boot/bin/MacDisplay.Boot.dll dist/release-boot/; fi  # test aid: the boot DLL the mod installs
echo "Built $OUT/macessentials_$VERSION.zip${DEBUG_AIDS:+ (WITH DEBUG AIDS, not for release)}; Metal library: $(cat metal/libvsmetal.sha256 2>/dev/null | cut -c1-16 || echo none)"
