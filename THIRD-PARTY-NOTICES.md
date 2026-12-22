# Third-party notices

Mac Essentials is MIT licensed (see [LICENSE](LICENSE)). The release zip also contains or builds on the following.

## glslang and SPIRV-Cross (in the Metal renderer library)

`libvsmetal.dylib`, embedded in the mod's DLL, is statically linked with these two libraries. Their source is not in this repository; `vsmetal/third_party/build.sh` fetches it.

| Library | Version | Copyright | Licence |
|---|---|---|---|
| [glslang](https://github.com/KhronosGroup/glslang) | tag `vulkan-sdk-1.4.370.0` | The Khronos Group, LunarG, Google, 3Dlabs, NVIDIA and others | BSD-3-Clause, BSD-2-Clause, MIT, Apache-2.0 and others, file by file: [full text](vsmetal/third_party/licenses/glslang-LICENSE.txt) |
| [SPIRV-Cross](https://github.com/KhronosGroup/SPIRV-Cross) | tag `vulkan-sdk-1.4.370.0` | Arm Limited and others | Apache-2.0 (also offered under MIT): [full text](vsmetal/third_party/licenses/SPIRV-Cross-LICENSE.txt) |

## AMD FidelityFX Super Resolution 1.0 (RCAS)

The upscaler's sharpening pass (`src/Temporal/Shaders/mefx-taau-rcas.fsh`) follows AMD's RCAS algorithm.

> Copyright (c) 2021 Advanced Micro Devices, Inc. All rights reserved.
>
> Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:
>
> The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.
>
> THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.

## Vintage Story

Vintage Story, its code, shaders and art belong to Anego Studios and are not covered by this repository's licence. This repository and the release contain no game files. The mod edits some of the game's shaders in memory, and to do so it quotes the lines it looks for. The upscaler's overlay pass uses a few functions of the game's final shader: it reads them from the installed game when its shaders are loaded.
