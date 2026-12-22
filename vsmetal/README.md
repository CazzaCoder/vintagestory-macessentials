# vsmetal: the Metal renderer

`libvsmetal.dylib` implements, on Metal, the OpenGL functions that Vintage Story and its mods call. The mod's boot layer (`src/Metal/`) points OpenTK's OpenGL tables at it, so the game and every mod render through it without knowing. The library doesn't link OpenGL.

## How a call gets there

1. The game calls `GL.BindBuffer(...)`; OpenTK calls the address the boot layer got from `vsm_get_proc_address("glBindBuffer")`.
2. That is the exported function `vsm_glBindBuffer` (`core/gen/exports.mm`), which has the OpenGL prototype and calls `vsm::gl::BindBuffer(...)`.
3. Core implements the functions that record state or manage object names; the modules implement those that touch Metal. The files in `core/gen/` are generated; the generator is not included.
4. A function that isn't implemented logs its name once, sets `GL_INVALID_OPERATION` and returns 0.

| Folder | What |
|---|---|
| `include/vsmetal.h` | the C API (everything that isn't an OpenGL function) |
| `core/` | OpenGL state, object names, `glGet*`, device and command stream |
| `m1_buffers/`, `m2_textures/`, `m3_framebuffers/` | buffers; textures and samplers; framebuffers, clears and copies |
| `m4_shaders/` | shader and program objects, uniforms, the shader cache |
| `m5_pipeline/`, `m6_draws/`, `m7_queries/`, `m8_present/` | pipeline state; draws; queries and readback; windows and presentation |
| `translator/` | GLSL to Metal Shading Language, through glslang and SPIRV-Cross |
| `third_party/` | the script that fetches and builds glslang and SPIRV-Cross, and their licences |

[CONVENTIONS.md](CONVENTIONS.md) has the decisions the modules share: image orientation, depth, winding, formats, and where Apple's OpenGL differs from the specification.

## Build and test

Needs an Apple silicon Mac, the Xcode command line tools, CMake and git.

```bash
third_party/build.sh   # once: downloads and builds glslang and SPIRV-Cross
./build.sh             # build/libvsmetal.dylib
./build.sh test        # builds, then runs tests/ and m*/tests/ (no window opens)
./build.sh test m2     # only the module tests whose path contains "m2", and tests/
```

Diagnostics, from the environment: `VSMETAL_COUNT=1` (calls per function), `VSMETAL_TRACE=1` (every call), `VSMETAL_LOG_LEVEL=0..3`, `VSMETAL_LOG_FILE=path`, `VSMETAL_DISABLE=1` (use Apple's OpenGL).
