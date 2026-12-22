#!/bin/bash
# Fetches (once) and builds the two libraries the shader translator uses, as static libraries in install/.
#   glslang      GLSL -> SPIR-V                     https://github.com/KhronosGroup/glslang
#   SPIRV-Cross  SPIR-V -> Metal Shading Language   https://github.com/KhronosGroup/SPIRV-Cross
# Needs git, CMake and the Xcode command line tools. Their licences are in licenses/.
set -euo pipefail
cd "$(dirname "$0")"
TAG=vulkan-sdk-1.4.370.0
for name in glslang SPIRV-Cross; do
  [ -d "$name" ] || git clone --depth 1 --branch "$TAG" "https://github.com/KhronosGroup/$name.git"
done
common=(-DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 "-DCMAKE_INSTALL_PREFIX=$PWD/install")
cmake -S glslang -B build/glslang "${common[@]}" -DENABLE_OPT=OFF -DENABLE_HLSL=OFF -DBUILD_EXTERNAL=OFF
cmake -S SPIRV-Cross -B build/spirv-cross "${common[@]}" -DSPIRV_CROSS_STATIC=ON -DSPIRV_CROSS_SHARED=OFF -DSPIRV_CROSS_ENABLE_TESTS=OFF
for name in glslang spirv-cross; do
  cmake --build "build/$name" -j "${JOBS:-4}"
  cmake --install "build/$name"
done
echo "installed in $PWD/install"
