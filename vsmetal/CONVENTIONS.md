# VSMetal conventions

The one place where the cross-module decisions are written down. The numbers live in `core/vsm/conventions.h`; change both together.

They agree with the shader translator's header, `translator/include/vsm_shader.h`. Modules are named M1 to M8 after their folders (`m1_buffers` ... `m8_present`).

Status words used below: **decided**, **verify** (decided, but still to be confirmed against Apple's GL), **open** (not decided). "Measured" means measured against Apple's GL on an M4 Pro, macOS 27. "The inventory" is the list of GL functions that the game and 37 mods call.

## 1. Image orientation: GL row order everywhere, one flip at present (decided)

- Every vertex function ends by negating clip-space Y (the translator does this unless told otherwise; `VSM_LINK_NO_Y_FLIP` is never used).
- So every render target, including each window's framebuffer 0, holds its image in **OpenGL's row order**: the first row in memory (Metal's row 0, "top" in Metal terms) is GL's bottom row.
- Consequences, all "do nothing":
  - texture uploads and readbacks copy rows as they are (GL's first row is Metal's row 0);
  - `gl_FragCoord.xy`, `texelFetch` addresses and `dFdy` need no fix-up;
  - `glViewport` and `glScissor` rectangles are passed to Metal unchanged (`MTLViewport.originY = y`, `MTLScissorRect.y = y`). M5 only clamps the scissor to the pass size, which Metal requires;
  - sampling a render target with GL texture coordinates gives what GL gives.
- The only flip is M8's copy of framebuffer 0 to the drawable (and anything else that shows a texture to the user). `m7::readDefaultFramebuffer` and `glReadPixels` return memory order, which is already bottom-row-first.
- Cube maps: faces are uploaded as given and sampled with the direction as given. GL and Metal use the same face layout; nothing renders to a cube face today (if a mod does, the Y flip applies like any other target, and that case needs its own check).

## 2. Winding and culling (decided)

- The Y flip mirrors every triangle, so GL's counter-clockwise front faces reach Metal clockwise: `setFrontFacingWinding:MTLWindingClockwise` (`kFrontFacingWinding`). `glFrontFace` is never called by the inventory's callers; `frontFacingWindingFor()` handles `GL_CW` if a mod does.
- `glCullFace` maps straight through (BACK → back, FRONT → front). `GL_FRONT_AND_BACK` culls every triangle: M5 reports the draw as a no-op for triangle primitives.
- `gl_FrontFacing` therefore keeps its GL meaning.

## 3. Depth (decided)

- Clip-space z is converted **after `main` returns**: `z' = (z + w) / 2` (translator). The game's shaders read and edit `gl_Position` in GL clip space (`gl_Position.w += …` depth bias in 8 programs), so the projection matrices are never touched.
- `MTLViewport.znear/zfar` = the clamped `glDepthRangef` values (`g.depthRangeNear/Far`; the game's `(0, 20000)` is `(0, 1)`).
- Depth textures therefore hold the same window-space depth as on GL. Shaders that unproject with `depth * 2 − 1`, and `gl_FragDepth = gl_FragCoord.z + offset`, are unchanged.
- `GL_DEPTH_COMPONENT32` (and 24, 16, 32F) → `MTLPixelFormatDepth32Float`. Framebuffer 0: `Depth32Float_Stencil8` (the game's window asks for 24/8; Apple GPUs have no 24-bit depth format).
- What Apple's GL does with depth data (M2, CGL probes on this Mac), and what the backend does:
  - `GL_DEPTH_COMPONENT16` is stored at 16 bits by Apple. Kept at `Depth32Float` here (never less precision); readbacks of DEPTH16 textures can differ from Apple's in the low bits. Nothing in the game or the inventory uses DEPTH16.
  - Apple clamps depth **uploads** to [0, 1] for `GL_DEPTH_COMPONENT32F` too (the GL spec says 32F is not clamped). Implemented as Apple.
  - Depth readbacks into integer types go through a 24-bit value on Apple (USHORT = d24 >> 8 for fixed-point formats, UINT about d24 replicated). Implemented as Apple.
- Depth test disabled means no depth writes either, as in GL.

## 4. `gl_FragCoord`, `gl_VertexID`, instancing (decided)

- `gl_FragCoord` is Metal's `[[position]]` unchanged (follows from section 1).
- `gl_VertexID` is Metal's `vertex_id`: both include the base vertex / first vertex.
- `gl_InstanceID` is not used by any shipped shader. Metal's `instance_id` includes the base instance and GL's does not; all draws use base instance 0, so they agree.

## 5. Provoking vertex for `flat` varyings (decided; verify)

- GL takes a flat varying from the **last** vertex of a primitive, Metal from the **first**, and Metal has no switch.
- The translator reports per program whether any flat varying can differ between the vertices of a primitive (`VSM_PROG_FLAT_MAY_DIFFER` → `m4::Reflection::flatMayDiffer`). Only those programs are affected.
- For them M6 draws with `IndexOrder::LastVertexFirst`: `m1::indexBufferForDraw` returns a shadow index buffer in which each primitive is rotated so GL's last vertex comes first. Triangles `(a, b, c) → (c, a, b)` (same winding), lines `(a, b) → (b, a)`. Offsets and counts are unchanged. Non-indexed draws and strips of such programs are converted by M6 to a generated list (scratch index buffer).
- Programs with `flatMayDiffer == false` draw from the application's index buffer untouched (no copy, no cost).
- **Verify (M6):** chunk draws (`chunkopaque` and friends carry `flat int renderFlags`) match the reference image at geometry where flags differ per vertex.

## 6. Vertex data (decided; one item to verify)

- GL attribute location `i` = Metal attribute `i` = vertex-descriptor layout `i` = vertex buffer slot `i` (0–15). Descriptor offset is always 0; the attribute's GL byte offset is the buffer binding offset at draw time. An interleaved buffer is bound at several slots with different offsets. Buffer objects and offsets are therefore not part of the pipeline key; `vertexLayoutId()` (keys.h) is.
- Integer shader inputs (`in int`, `in uint`, …) are fed by `glVertexAttribIPointer` data, with integer vertex formats. **Metal requires the format's signedness to match the input's** (measured by M5: "Vertex attribute a(0) of type int cannot be read using MTLAttributeFormatUInt"; `UChar*` into `int` likewise):
  - 32-bit data of the other signedness: the format of the shader's signedness (same bits; the game's `in int renderFlags` is fed `GL_UNSIGNED_INT`);
  - 8- and 16-bit data of the other signedness (`UNSIGNED_BYTE`/`UNSIGNED_SHORT` into `int`, `BYTE`/`SHORT` into `uint`): the data's own format, and M4 links a feed variant that declares the input with the data's signedness and converts (`int(uint)` zero-extends, `uint(int)` keeps the sign-extended bits, which is GL's value). Part of the variant key like the 32-bit feeds.
- Float shader inputs:
  - float data, normalised integer data, and non-normalised 8- and 16-bit integer data use the matching `MTLVertexFormat`; Metal converts to float (translator's finding);
  - non-normalised **32-bit** integer data (`GL_INT` / `GL_UNSIGNED_INT` through `glVertexAttribPointer`) is not converted by Metal: M4 links a variant of the vertex function with an integer feed for that location (`vsm_link_options.attrib_feeds`), keyed by the vertex layout;
  - `GL_INT_2_10_10_10_REV` normalised → `MTLVertexFormatInt1010102Normalized`.
- An input the shader reads but the vertex array does not enable gets GL's default generic attribute `(0, 0, 0, 1)`: M5 points that slot at a constant buffer with `MTLVertexStepFunctionConstant`.
- **Alignment (closed by M5):** no restriction found on this hardware (arm64 only). Byte offsets 1–3 and strides that are not multiples of 4 (2, 3, 5, 7, 9, 13, 17 …) are accepted by Metal's validation and fetch exact values for every format row; nothing has to be repacked.
- **Signed normalised data (verify, M6):** Metal converts with GL 4.2+'s rule `max(c / (2^(b-1) - 1), -1)`, not GL 4.1's `(2c + 1) / (2^b - 1)`. Apple's GL reports 4.1 but runs on Metal, so it very likely does the same; the `INT_2_10_10_10_REV` normals of every chunk and entity mesh will show it (under the 4.1 rule a 0 component would read 1/1023).

## 7. Texture formats (decided; one item to verify)

| GL internal format (and upload format) | Metal storage | Notes |
|---|---|---|
| `GL_RGBA8`, `GL_RGBA` with RGBA data or no data | `RGBA8Unorm` | |
| `GL_RGBA8`, `GL_RGBA` first given **BGRA** data | `BGRA8Unorm` | uploads and BGRA readbacks are plain copies; shaders see RGBA either way. `Texture::mtlFormat` says which, and pipeline keys use it. A later upload in the other byte order is converted on the CPU |
| `GL_RGB8`, `GL_RGB` (bytes) | `RGBA8Unorm`, `alphaIsOne` | |
| `GL_RGB` with `GL_FLOAT`, `GL_RGB32F` | `RGBA32Float`, `alphaIsOne` | Apple GL allocates RGB32F for the SSAO target; same precision |
| `GL_RGB16F` | `RGBA16Float`, `alphaIsOne` | |
| `GL_RGBA16F`, `GL_RGBA32F`, `GL_R16F` | same-named Metal formats | three-channel **uploads** into them are expanded on the CPU |
| `GL_RGBA16` | `RGBA16Unorm` | `GL_SHORT` source data is converted as GL specifies (`max(c / 32767, −1)`, then clamped to [0, 1]) |
| `GL_DEPTH_COMPONENT*` | `Depth32Float` | `isDepth` |
| `GL_RGBA` (unsized) with SHORT/USHORT/INT data, HALF_FLOAT, FLOAT | `RGBA16Unorm`, `RGBA16Float`, `RGBA32Float` | Apple picks the precision of an unsized format from the upload type (M2, measured); only byte types give RGBA8 |
| anything else | add a row here first | never guess silently: log once and set `GL_INVALID_ENUM` |

- **`alphaIsOne` rule** (GL formats with no alpha channel stored in a four-channel Metal texture). The stored alpha is never relied on, so no initialisation is needed:
  - sampling: M2 binds a texture view whose swizzle maps alpha to one (`m2::textureForSampling`);
  - rendering: M5 removes alpha from that attachment's write mask and rewrites blend factors that read destination alpha as GL would see them (`DST_ALPHA` → `ONE`, `ONE_MINUS_DST_ALPHA` → `ZERO`, `SRC_ALPHA_SATURATE` → `ZERO`). `PassLayout::alphaIsOneMask` carries which draw buffers are affected;
  - readback: M7 and M2 return alpha = 1 (255) for such textures.
- Textures are created with `MTLStorageModeShared` on unified-memory devices so readbacks and in-place uploads need no blit; with private storage otherwise.
- Upload conversions follow Apple's GL, measured by M2 on every 8- and 16-bit value and every half: float → half **truncates** (rounds toward zero; |x| ≥ 65536 → inf), NaN → 1.0 for normalised targets, `GL_SHORT` → RGBA16 by GL's signed-to-unorm rule.
- `GL_TEXTURE_MAX_LEVEL` and `glGenerateMipmap`: Apple regenerates defined levels above MAX_LEVEL but marks only base+1 .. MAX_LEVEL defined; a sub-upload into any other level is `GL_INVALID_OPERATION`. Implemented as Apple.
- Targets: `GL_TEXTURE_2D`, `_CUBE_MAP`, `_2D_ARRAY`, `_3D` have storage. `GL_TEXTURE_1D`, `_1D_ARRAY`, `_RECTANGLE`, `_CUBE_MAP_ARRAY`, `_BUFFER`, `_2D_MULTISAMPLE(_ARRAY)` are bound, queried and target-checked exactly as on Apple's GL. Texture object 0 of each target is a real default texture (uploads and `glTexParameter` with name 0 bound work, as on Apple).
- **Verify (M2):** the game sets `GL_TEXTURE_MAX_ANISOTROPY` = 16 on every loaded texture while using `GL_NEAREST` magnification. How Apple's GL combines the two must be matched from the reference images (block textures seen at grazing angles), not assumed.

## 8. Samplers (decided)

- Sampler state belongs to the texture (or to the sampler object bound on the unit, which overrides it) and can change between draws. M2 resolves `(SamplerParams, SampleAs)` to a cached `MTLSamplerState`; `SamplerParams::version` makes the per-object check one compare.
- Border colour: Metal has transparent black, opaque black and opaque white. Exactly those GL border colours map; the game only uses opaque white and the default transparent black. Any other colour: log once, use the nearest of the three. **Open:** shader-side border emulation if a mod is ever found that needs it.
- LOD bias: `MTLSamplerDescriptor.lodBias` exists from macOS 26 (`dev.supportsLodBias`). The game only sets 0. On older systems a non-zero bias is logged once and ignored. **Open:** shader-side bias for macOS 14–15 if a mod needs it.
- Comparison samplers: a shadow sampler (`SampleAs::DepthCompare`) uses the texture's `compareFunc`. If the texture's `compareMode` is `GL_NONE` the GL result is undefined; use `LEQUAL` semantics and log once.
- A depth texture read through a non-shadow sampler (`texelFetch` on the scene depth) is bound as it is; the translator declares the matching Metal texture type.

## 9. Things accepted but not reproduced (decided; first one to verify)

- `glLineWidth`: **closed (measured)**: Apple's forward-compatible core context rejects any width above 1 with `GL_INVALID_VALUE` and keeps the old width (`GL_ALIASED_LINE_WIDTH_RANGE` = `GL_SMOOTH_LINE_WIDTH_RANGE` = 1..1); widths up to 1 are accepted. Core does the same, so the block-selection outline (width from the settings, up to 16) is one pixel wide on Apple's GL too, and the game's start-up `glLineWidth(1.5)` gets the same error. `GL_LINE_SMOOTH` is accepted and not reproduced (M6 to compare the outline with the reference images).
- `glPolygonMode`: only `GL_FRONT_AND_BACK` is accepted; `GL_FRONT` / `GL_BACK` are `GL_INVALID_ENUM` and change nothing, as on Apple's core profile (vsimgui's restore path gets the same errors as on Apple).
- `glDebugMessageCallback`: stored, never called.
- Geometry shaders: `glCreateShader(GL_GEOMETRY_SHADER)` returns a shader whose compile fails with a clear log line.
- SSBO path (`#version 430`, binding 3): not supported; the `allowSSBOs` setting must stay off, as on Apple GL.
- Persistent mapping (`glBufferStorage` with `MAP_PERSISTENT`): implemented by M1 because it is trivial on shared buffers, although the game cannot reach it on macOS.
- Found by M5 (each logged once when it occurs; none occurs in the game): `GL_PRIMITIVE_RESTART(_FIXED_INDEX)` (Metal restarts strips at the all-ones index whether enabled or not; list draws unaffected); `GL_CLIP_DISTANCEn` (Metal clips with every distance the vertex function writes, enabled or not); `glPointSize` (Metal takes the size from the shader); `glPolygonMode(GL_POINT)` (triangle draws skipped with `GL_INVALID_OPERATION`); sample coverage, sample shading and sample mask on multisampled passes (none exist).

## 10. Identity (decided)

- `glGetString`, `glGetStringi` and the limits report what Apple's GL reports on the same machine. Defaults are built in (`core/src/get.mm`): vendor, renderer = Metal device name, GLSL "4.10", version "4.1 Metal - 91.7", and **the 43 extensions in Apple's order**, all as recorded on an M4 Pro (`src/Metal/apple-gl-strings.txt` in the mod). Limits from the same recording: `GL_MAX_UNIFORM_BUFFER_BINDINGS` 80, `GL_UNIFORM_BUFFER_OFFSET_ALIGNMENT` 256; `GL_MAX_VARYING_COMPONENTS` is `GL_INVALID_ENUM`, as on Apple's core profile.
- The extension list is a promise to mods. Where an extension's functions are not implemented (timer queries, transform feedback, tessellation, subroutines, separate shader objects, draw indirect, viewport arrays, fp64 attributes), a mod that tests for it and calls them reaches the logging trampoline. So the names of extensions that are not implemented are left out (`kWithheldExtensions` in `core/src/get.mm`).
- The seam should read the real strings from the GL context GLFW created and pass them with `vsm_set_identity_string` / `vsm_set_limit` before the first GL call, which makes the answer right on any Mac and any macOS version.
- On macOS the game itself never reads the extension list.

## 11. Metal slot numbers (decided)

See `core/vsm/conventions.h`: vertex buffers 0–15 by attribute location; a stage's packed loose-uniform block at 16; named uniform block `k` of the program at 17 + `k`; 30 reserved; texture and sampler slot `s` for the program's sampler uniform `s`. M4 links every program with `uniform_buffer_slot = kSlotDefaultUniforms`.

## 12. Object names (decided)

- Names are handed out as Apple's GL does (measured): a `glGen*` of **one** name returns the lowest free name; a `glGen*` of **n > 1** names returns the lowest run of n consecutive free names, extending past the highest name when no run is long enough (8 textures, delete 6 2 4: one at a time gives 2, 4, 6, 9; then delete 3 5 7: two at once give 10, 11; one more gives 3). Per object type, starting at 1. Shaders and programs share one sequence (the recording shows shader 1, shader 2, program 3; deleting shader 1 and program 3 gives them back). Matching Apple's numbering is not needed by the game but keeps replays comparable.
- A name returned by `glGen*` that was never bound has no object yet. Binding a name that was never generated is `GL_INVALID_OPERATION` (core profile).

## 13. Errors (decided)

- GL usage errors: `VSM_GL_ERROR(code, "why")`; first error wins until `glGetError`. The game calls `glGetError` about twice a frame and logs what it gets, so a spurious error is a visible regression.
- A weak stub for an entry point whose module is not written sets **no** error (it logs once).
- A function outside the inventory sets `GL_INVALID_OPERATION` and logs its name once.
- Backend bugs: `VSM_ASSERT`. Never crash the game for a GL usage error.
