#!/bin/bash
# Builds build/libvsm_shader.a: the GLSL to Metal Shading Language translator (glslang, then SPIRV-Cross).
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
TP="$(cd "$HERE/../third_party/install" && pwd)"
OUT="$HERE/build"
mkdir -p "$OUT/obj"
# Hidden visibility: linked into libvsmetal.dylib, none of the translator's symbols may be exported (they could clash
# with another copy of glslang or SPIRV-Cross in the game process). Static linking is unaffected.
CXXFLAGS=(-std=c++17 -O2 "-ffile-prefix-map=$(dirname "$HERE")=vsmetal" -arch arm64 -mmacosx-version-min=14.0 -fvisibility=hidden -fvisibility-inlines-hidden
          -Wall -Wextra -Wno-unused-parameter "-I$TP/include" "-I$HERE/include")
pids=()
for f in compile link program spv_scan varying_pack; do
  nice xcrun clang++ "${CXXFLAGS[@]}" -c "$HERE/src/$f.cpp" -o "$OUT/obj/$f.o" & pids+=($!)
done
for p in "${pids[@]}"; do wait "$p"; done
rm -f "$OUT/libvsm_shader.a"
ar rcs "$OUT/libvsm_shader.a" "$OUT"/obj/{compile,link,program,spv_scan,varying_pack}.o
echo "built $OUT/libvsm_shader.a"
