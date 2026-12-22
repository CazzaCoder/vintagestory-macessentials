#!/bin/bash
# Builds build/libvsmetal.dylib (arm64, macOS 14+) from core/ and every module folder m*_*/.
#   ./build.sh            release build
#   ./build.sh debug      -O0, VSM_DEBUG (asserts abort)
#   ./build.sh test       release build, then build and run tests/ (core) and m*_*/tests/*.mm (modules)
#   ./build.sh test m2    the same, but only module tests whose path matches the second argument
# The dylib exports exactly vsm_gl*, the vsm_* of include/vsmetal.h and vsr_backend (build/exported_symbols.txt).
set -euo pipefail
cd "$(dirname "$0")"
MODE="${1:-release}"
OUT=build
OBJ=build/obj-$([ "$MODE" = debug ] && echo debug || echo release)
mkdir -p "$OBJ"

CXX="xcrun clang++"
# -fno-c++-static-destructors : the game's exit() runs on its signal thread while the main thread is
# still rendering; static destructors of vsm::g and the module tables would free them under it. Nothing needs them.
FLAGS=(-arch arm64 -mmacosx-version-min=14.0 -std=c++20 -fobjc-arc -fno-exceptions -fno-rtti -fvisibility=hidden
       -fvisibility-inlines-hidden -fno-c++-static-destructors -Wall -Wextra -Wno-unused-parameter -Wno-deprecated-declarations
       "-ffile-prefix-map=$PWD=vsmetal" -I. -Iinclude -Icore -Icore/gen)
if [ "$MODE" = debug ]; then FLAGS+=(-O0 -DVSM_DEBUG=1); else FLAGS+=(-O2); fi

# Third-party translator libraries, linked only when module M4 asks for them (it creates m4_shaders/LINK_SHADERS).
LIBS=(-framework Metal -framework QuartzCore -framework AppKit -framework Foundation -framework IOSurface)
if [ -f m4_shaders/LINK_SHADERS ]; then
    TP=third_party/install
    [ -f $TP/lib/libglslang.a ] || { echo "build glslang and SPIRV-Cross first: third_party/build.sh" >&2; exit 1; }
    [ -f translator/build/libvsm_shader.a ] || translator/build.sh
    FLAGS+=(-I$TP/include)
    # shellcheck disable=SC2046
    LIBS+=($(ls $TP/lib/*.a) $(cat m4_shaders/LINK_SHADERS))
fi

objs=()
pids=()
for src in core/src/*.mm core/gen/*.mm core/gen/*.S m[1-8]_*/*.mm m[1-8]_*/*.cpp m[1-8]_*/*.S; do
    [ -e "$src" ] || continue
    o="$OBJ/$(echo "$src" | tr '/' '_').o"
    objs+=("$o")
    if [ ! -e "$o" ] || [ "$src" -nt "$o" ] || [ -n "$(find core/vsm core/gen include m[1-8]_* -name '*.h' -newer "$o" 2>/dev/null | head -1)" ]; then
        case "$src" in
            *.S) $CXX -arch arm64 -mmacosx-version-min=14.0 -c "$src" -o "$o" & ;;
            *.cpp) $CXX "${FLAGS[@]}" -fno-objc-arc -c "$src" -o "$o" & ;;
            *) $CXX "${FLAGS[@]}" -c "$src" -o "$o" & ;;
        esac
        pids+=($!)
    fi
done
for p in "${pids[@]:-}"; do [ -z "$p" ] || wait "$p"; done

# Export only the GL thunks (vsm_gl*), the vsm_* functions of include/vsmetal.h and vsr_backend. Without the list the
# translator's static libraries (glslang, SPIRV-Cross, the vsm_shader C API) would be exported too and could clash
# with another copy of them in the game process.
EXPORTS="$OUT/exported_symbols.txt"
{ echo "_vsm_gl*"; echo "_vsr_backend"; sed -n 's/^VSM_EXPORT[^(]*[ *]\(vsm_[a-z_0-9]*\)(.*/_\1/p' include/vsmetal.h; } > "$EXPORTS"
$CXX -arch arm64 -mmacosx-version-min=14.0 -dynamiclib -o "$OUT/libvsmetal.dylib" "${objs[@]}" "${LIBS[@]}" \
    -install_name @rpath/libvsmetal.dylib -Wl,-dead_strip -Wl,-S -Wl,-exported_symbols_list,"$EXPORTS"
echo "built $OUT/libvsmetal.dylib ($(nm -gU "$OUT/libvsmetal.dylib" | grep -c ' T _vsm_gl') GL entry points, $(nm -gU "$OUT/libvsmetal.dylib" | grep -c ' T ') exported functions)"

if [ "$MODE" = test ]; then
    # Module tests (m*_*/tests/*.mm) are linked with the backend's object files, not the dylib, so they can call the
    # internal C++ interfaces (vsm::m1::..., vsm::g) as well as the exported entry points. Each is run with no arguments.
    for t in m[1-8]_*/tests/*.mm; do
        [ -e "$t" ] || continue
        case "$t" in *"${2:-}"*) ;; *) continue ;; esac
        exe="$OUT/$(echo "${t%.*}" | tr '/' '_')"
        $CXX "${FLAGS[@]}" -o "$exe" "$t" "${objs[@]}" "${LIBS[@]}"
        echo "run  $exe"
        "$exe"
    done
    for t in tests/*.c tests/*.mm; do
        [ -e "$t" ] || continue
        exe="$OUT/$(basename "${t%.*}")"
        case "$t" in
            *.c) xcrun clang -arch arm64 -mmacosx-version-min=14.0 -std=c11 -Wall -Iinclude -o "$exe" "$t" ;;
            *) $CXX "${FLAGS[@]}" -o "$exe" "$t" -L"$OUT" -lvsmetal -Wl,-rpath,@executable_path "${LIBS[@]}" ;;
        esac
        case "$(basename "$t")" in check_*) echo "ok   $(basename "$t") (compile-time check)"; continue ;; esac
        echo "run  $exe"
        "$exe" "$OUT/libvsmetal.dylib"
    done
fi
