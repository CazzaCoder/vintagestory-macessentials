<p align="center"><img src="art/modicon.png" width="160" alt="Mac Essentials icon"></p>

# Mac Essentials for Vintage Story (beta)

Fixes and speed-ups for Vintage Story on **Apple Silicon Macs**: proper fullscreen, the notch and Retina, plus faster rendering on Apple's OpenGL. On Windows, Linux and Intel Macs the mod loads and does nothing, so it's safe in a shared modpack.

(Called Mac Display up to 0.9.2; the mod ID is still `macdisplay`.)

![Before and after on a 16" MacBook Pro](docs/before-after.png)

## Display

The game's "Fullscreen" on a Mac switches the display to a low resolution (1920x1200 on a 16" MacBook Pro), so the picture is blurry, stops below the notch, and the game minimises whenever you Cmd-Tab away.

- **Fullscreen uses the whole display**, including the strips either side of the notch, at the display's own resolution. Only dialogs that would sit behind the notch are moved down; the main menu sidebar, minimap and other corner HUD stay at the top.
- **Cmd-Tab just works**: the game stays put and the menu bar and Dock come back for other apps.
- **Window modes like a normal Mac game**: windowed, borderless fullscreen, a macOS fullscreen Space, or true exclusive fullscreen at a resolution you pick ("Fullscreen + Always on top").
- **Retina rendering (optional)** at the panel's real resolution, with a render-resolution picker to trade sharpness for frame rate. Menus, settings and world creation screens are laid out correctly at Retina.
- **External displays**: the notch is read from whichever display the game is on; a "Notch padding" slider lets you override it.

## Performance

macOS runs OpenGL on top of Metal, and Apple's driver stalls in places where Windows and Linux drivers don't. Four fixes, each with its own switch:

- **Faster animated creatures.** Every animated creature rewrites the same uniform buffer right before it's drawn, and each rewrite made Apple's driver stop and submit work to the GPU (2–3 ms a frame near a few animals). The mod replaces the buffer whole instead, which the driver handles without waiting.
- **Faster chunk loading.** New terrain is written straight into the chunk buffers, as the game already does on Windows and Linux, instead of through a call that stalls on macOS (measured at up to half of each frame while travelling at a high view distance). Freed chunk slots are kept for 3 frames before reuse, so the GPU never reads half-written data.
- **Shaders macOS rejects.** Apple's OpenGL refuses three of the game's shaders (aurora, a sun/moon shader with SSAO on, and the mechanical-power gears) that other drivers accept, and the game then logs an OpenGL error every frame. The mod patches and loads them; this works for mods' shaders too.
- **Lighter terrain shaders.** The terrain shaders (chunkopaque, chunktopsoil) pass 48 values per vertex to the fragment stage, and Apple's tile-based GPUs write every one to memory. 15 are a uniform or an exact linear function of values the fragment shader already has (fog colour, worldPos.w, camera-space position, shadow-map xyz, SSAO normal xyz), so they're rebuilt there. Same picture in same-session captures; opaque-pass vertex time 7.0 → 5.7 ms (Instruments, Metal System Trace). Each piece is applied only if the exact game lines are there, and the game's shaders are used if anything fails to compile or link.

Measured on a 16" MacBook Pro (M4 Pro), view distance 256, standing near animals:

| Render resolution | Without | With |
|---|---|---|
| 1728x1117 (CPU-bound) | 80 fps, 1% low frame 15–18 ms | 116 fps, 1% low frame 10.6 ms |
| 3456x2234, native Retina (GPU-bound) | 43–44 fps | 51.5 fps |

The lighter terrain shaders add 8.7% at 1728x1117 (114 → 124 fps, GPU-bound in that view) and 1.9% at native. With a 33-mod pack, all fixes off vs on: 60 → 99 fps at 1728x1117, 37.5 → 48 fps at native.

Your gain depends on your Mac, settings, mods and how many creatures are around.

## Other fixes

The windowed game no longer grows by the title bar's height every launch; the Credits screen no longer shows a black box at high GUI scales; "Direct mouse mode" (unsupported on macOS) is switched off; VSImGui windows (Config lib) are clipped in pixels at Retina instead of points, so they draw fully.

![The Mac Essentials settings dialog at Retina](docs/screenshot-settings.jpg)

Settings: in a world, press **Ctrl+F9** or type `.macessentials`. They're stored per computer in `VintagestoryData/MacDisplay/settings.json` (the folder keeps the mod's old name so updates don't lose settings).

Install from the [Vintage Story mod database](https://mods.vintagestory.at/show/mod/84158), or drop the zip into `VintagestoryData/Mods`.

## The boot layer (needed for Retina)

Window modes, the notch and the performance fixes work as soon as the mod is installed. Retina rendering, and starting straight into the right mode, need code that runs before any mod normally can. In a world, press Ctrl+F9 → **Install boot layer**, then restart the game. It:

- copies `MacDisplay.Boot.dll` into the game's app folder and names it in `Vintagestory.runtimeconfig.json` as a .NET startup hook;
- sets `NSHighResolutionCapable` to true in `Info.plist`.

Originals are backed up to `VintagestoryData/MacDisplay/backup/`. Remove it from the same dialog, by reinstalling the game, or turn it off with an empty file `VintagestoryData/MacDisplay/disabled`. On game versions it wasn't tested on, Retina stays off; if it can't hook the window at all it removes itself.

## Building

Requirements: an Apple Silicon Mac, Vintage Story installed at `/Applications/Vintage Story.app`, and the .NET SDK (8 or later; the build references the game's .NET 10 runtime assemblies).

```bash
./build.sh                # release: dist/macessentials_<version>.zip
DEBUG_AIDS=1 ./build.sh   # adds test aids, into dist/debug (never release this build)
```

Override paths with `-p:VSPath=...` / `-p:NetRuntime=...` (see `Directory.Build.props`).

### Test aids (DEBUG_AIDS builds only)

Inert unless their trigger files exist in `<data>/MacDisplay/`:

- `debug-capture`: saves the displayed frame (front buffer) as BMP after mode changes and on script `capture` steps;
- `debug-menu-script`: a main-menu tour (every menu, settings tab and world-creation screen) for layout checks at Retina and 1x;
- `debug-script`: scripted in-world steps (window modes, F11, Cmd-Tab, frame timing with per-caller GPU upload times, test dialogs, camera turns);
- `debug-worldgen.json`: seed and worldgen overrides for new benchmark worlds;
- `MACDISPLAY_VANILLA=1`: the mod changes nothing (for "before" screenshots).

Run against a separate data folder: `open -a "Vintage Story" --args --dataPath <dir>`.

## Layout

| Path | What |
|---|---|
| `src/Boot.cs` | .NET startup hook entry; safety gates |
| `src/Core.cs` | window modes, Retina scale, notch safe area |
| `src/Patches.cs` | Harmony patches and transpilers |
| `src/Uploads.cs` | faster uniform-buffer and chunk uploads |
| `src/ShaderRepair.cs` | relinks shaders Apple's OpenGL rejects |
| `src/ShaderTrim.cs` | lighter terrain shaders (fewer per-vertex outputs) |
| `src/ImGuiFix.cs` | VSImGui clip rectangles at Retina |
| `src/CreditsFix.cs` | splits the over-tall Credits texture |
| `src/SettingsDialog.cs` | the Ctrl+F9 dialog |
| `src/Installer.cs` | installs/removes the boot layer |
| `art/` | icon, its generator script, and the before/after mockup script |
| `docs/` | screenshots |

## Status

Beta. Tested on one Mac: 16" MacBook Pro (M4 Pro), macOS 27, Vintage Story 1.22.7, built-in display; 0.10.1 also tested with a 33-mod pack. Reports from other Macs, external displays and scaled resolutions are very welcome: please include your Mac model, macOS version, display setup, and the `[MacEssentials]` lines from `VintagestoryData/Logs/client-main.log` plus `VintagestoryData/MacDisplay/boot.log`.

Not affiliated with Anego Studios. Vintage Story is a trademark of its owners.

## License

MIT, see [LICENSE](LICENSE).
