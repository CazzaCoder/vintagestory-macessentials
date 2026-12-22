<p align="center"><img src="art/modicon.png" width="160" alt="Mac Essentials icon"></p>

# Mac Essentials for Vintage Story

Fixes and speed-ups for Vintage Story on **Apple silicon Macs**: proper fullscreen, the notch, Retina, faster and smoother rendering, optional upscaling and an experimental Metal renderer. On Windows, Linux and Intel Macs the mod loads and does nothing, so it's safe in a shared modpack.

(Called Mac Display up to 0.9.2; the mod ID is still `macdisplay`.)

![Before and after on a 16" MacBook Pro](docs/before-after.png)

## Install

1. **Use the Apple silicon build of the game.** The default Mac download is the Intel build, which runs through Rosetta: slower, and Mac Essentials stays off there. On your [account page](https://account.vintagestory.at/), click **Show all available downloads** and pick the latest version's **Apple silicon** build.
2. Get the mod from the [Vintage Story mod database](https://mods.vintagestory.at/show/mod/84158), or put the zip in `VintagestoryData/Mods`, and load a world.
3. The mod installs its boot layer by itself ([what that is](#the-boot-layer)) and asks you to restart the game once.

Settings: press **Ctrl+F9** in a world, or type `.macessentials`.

![The Performance tab of the settings](docs/settings-performance.png)

## Display

The game's "Fullscreen" on a Mac switches the display to a low resolution (1920x1200 on a 16" MacBook Pro), so the picture is blurry, stops below the notch, and the game minimises whenever you Cmd-Tab away.

- **Fullscreen uses the whole display**, including the strips either side of the notch, at the display's own resolution. Anything that would sit behind the notch is moved down just below it.
- **Cmd-Tab just works**: the game stays put and the menu bar and Dock come back for other apps.
- **Window modes like a normal Mac game**: windowed, borderless fullscreen, a macOS fullscreen Space, or true exclusive fullscreen at a resolution you pick ("Fullscreen + Always on top").
- **Retina rendering** at the panel's real resolution, with a render-resolution picker to trade sharpness for frame rate (needs the boot layer).
- **External displays**: the notch is read from whichever display the game is on; a "Notch padding" slider lets you override it.

## Performance

macOS runs OpenGL on top of Metal, and Apple's driver is slow in places where Windows and Linux drivers aren't. These fixes sit under one switch, **Performance fixes** (on by default), and each has its own under Advanced:

- **Uploads that don't stall.** Animated creatures' uniform buffers are replaced whole, and new terrain is written straight into the chunk buffers, instead of through calls that make Apple's driver wait.
- **Lighter terrain shaders.** 15 of the 48 values each vertex passes on are rebuilt in the fragment shader, because Apple's tile-based GPUs write every one to memory.
- **Eight render savings** in how the frame is put together (see-through surfaces, ambient occlusion, bloom, shadow edges, clouds). They draw the same picture and lower no graphics setting. Each applies only if the game code and shader lines it was written against are there; otherwise it stays off. `.merender` lists them.
- **Shaders macOS rejects** (aurora, a sun and moon shader with SSAO on, the mechanical-power gears, and the same in mods) are repaired and loaded.
- **Shorter pauses.** Garbage-collection pauses of up to 140 ms are cut to about 16 ms (needs the boot layer).
- **Clean edges on falling water**: no more dark bars along waterfalls.

**Upscaling** (off by default) draws fewer pixels and rebuilds a full-size picture from several frames. Presets: Quality (75%), Balanced (62%), Performance (50%), and Auto, which follows the display's refresh rate. Distant detail gets a little softer.

**Metal renderer** (experimental, off by default) draws the game through Apple's Metal instead of Apple's OpenGL, with the same picture. It needs the boot layer and applies after a restart. If it fails, it falls back to OpenGL and says so in chat. The library is in [`vsmetal/`](vsmetal/README.md).

Measured on a 16" MacBook Pro (M4 Pro) with game 1.22.7, native 3456x2234, view distance 256, clear sky, standing still:

| | Average | 1% low |
|---|---|---|
| Without the mod's fixes | 52 fps | 47 fps |
| Performance fixes (default) | 66 fps | 58 fps |
| + Metal renderer | 96 fps | 89 fps |
| + Metal and Balanced upscaling | 129 fps | 116 fps |
| + Metal and Performance upscaling | 150 fps | 136 fps |

With a 37-mod pack, the fixes alone went from 70.5 to 97.8 fps. Your gain depends on your Mac, settings and mods.

## Other fixes

- **Mouse and scroll**: the camera no longer jumps when a menu closes, and the cursor behaves after Cmd-Tab.
- **Game keys beat macOS shortcuts**: Ctrl and Shift combined with movement keys reach the game.
- **Safe quit**: quitting by Ctrl-C or logging out no longer crashes the game while it shuts down (needs the boot layer).
- **Mod update messages**: one chat line per installed mod that has a newer version on the mod database. This is the mod's only network request, and it can be turned off.
- The windowed game no longer grows by the title bar's height every launch; the Credits screen no longer shows a black box at high GUI scales; "Direct mouse mode" (unsupported on macOS) is switched off; VSImGui windows (Config lib) draw fully at Retina.

## The boot layer

Retina, the shorter pauses, safe quit and the Metal renderer have to start before any mod normally can. So the first time you load a world, the mod installs a small boot layer into the game's app folder and tells you in chat. Restart the game once afterwards. It:

- adds `MacDisplay.Boot.dll` and names it in `Vintagestory.runtimeconfig.json` as a .NET startup hook;
- sets `NSHighResolutionCapable` to true in `Info.plist`;
- with the shorter pauses on, adds one garbage-collector setting to `Vintagestory.runtimeconfig.json`.

The original files are kept in `VintagestoryData/MacDisplay/backup/`. If macOS blocks the install, chat says so: allow Vintage Story in System Settings → Privacy & Security → App Management, then click **Install boot layer** in Ctrl+F9 → General.

- **Remove it** with the link in that chat line or Ctrl+F9 → General → Remove boot layer, then restart. The game's files are put back exactly, and it isn't installed again by itself.
- **Opt out** of the automatic install with Ctrl+F9 → General → "Install the boot layer automatically", or before the first start with an empty file `VintagestoryData/MacDisplay/disabled`, which also keeps an installed boot layer from doing anything.
- **Game updates** replace those files. On a game version the mod was tested on, it installs the boot layer again; on others it says so in chat and leaves it off.

## Building

You need an Apple silicon Mac with:

- Vintage Story 1.22.7 or 1.22.8 (Apple silicon build);
- the .NET SDK 8 or later, and the .NET 10 runtime, whose assemblies the build references;
- Python 3 (it reads the version from `modinfo.json`), and for the Metal library the Xcode command line tools, CMake and git.

```bash
vsmetal/third_party/build.sh   # once: downloads and builds glslang and SPIRV-Cross
vsmetal/build.sh               # the Metal library
./build.sh                     # dist/macessentials_<version>.zip
```

To skip the Metal renderer, run only `NO_METAL=1 ./build.sh`. Other settings are environment variables:

| Variable | Default |
|---|---|
| `DOTNET` | `~/.dotnet/dotnet` |
| `VSPath` | `/Applications/Vintage Story.app` (only read, never changed) |
| `NetRuntime` | `/usr/local/share/dotnet/shared/Microsoft.NETCore.App/10.0.7` |
| `METAL_DYLIB` | `vsmetal/build/libvsmetal.dylib` |

The upscaler's overlay pass uses a few functions of the game's own final shader. They are in neither this repository nor the release: `src/Temporal/Shaders/mefx-overlay.fsh` only names them, and the mod reads them from the game's loaded shader when it runs.

The build doesn't depend on where the tree is: no local path ends up in the files, and with the same tools, game version and Metal library `./build.sh` gives the same zip, byte for byte. Rebuilding the Metal library can give a file that differs slightly although its code is the same, because the linker sometimes orders its call stubs differently. Set `METAL_DYLIB` to the library from a release to compare a build with it.

The zip also holds `THIRD-PARTY-NOTICES.txt`: this mod's licence, [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md) and the full licence texts.

### Test aids

`DEBUG_AIDS=1 ./build.sh` adds test aids and builds into `dist/debug`. Never release that build. The aids do nothing unless their files exist in `<data>/MacDisplay/`:

- `debug-capture`: saves the displayed frame as BMP after mode changes and on script `capture` steps;
- `debug-menu-script`: a tour of the main menu for layout checks;
- `debug-script`: scripted steps in a world (window modes, frame timing, test dialogs, camera moves);
- `debug-worldgen.json`: seed and world generation settings for new test worlds.

`MACDISPLAY_VANILLA=1` in the environment makes the mod change nothing. Test with a separate data folder: `open -a "Vintage Story" --args --dataPath <dir>`.

## Layout

| Path | What |
|---|---|
| `src/Boot.cs`, `src/BootAuto.cs`, `src/Installer.cs` | the boot layer: start-up code, automatic install, install and remove |
| `src/Core.cs`, `src/Patches.cs`, `src/Display.cs` | window modes, Retina, the notch; the Harmony patches |
| `src/Fixes.cs`, `src/Uploads.cs`, `src/ShaderTrim.cs`, `src/ShaderRepair.cs`, `src/GcConfig.cs`, `src/LiquidDepthRes.cs` | the performance fixes |
| `src/Ledger/` | the render savings |
| `src/Temporal/`, `src/Upscaling.cs` | the upscaler |
| `src/Metal/` | switches the game to the Metal library, and back if it fails |
| `src/InputFix.cs`, `src/CursorFix.cs`, `src/ShortcutGuard.cs`, `src/QuitSignal.cs` | input, macOS shortcuts, safe quit |
| `src/ModUpdates.cs`, `src/RosettaNotice.cs`, `src/UpscaleHint.cs` | chat messages |
| `src/Settings.cs`, `src/SettingsDialog.cs` | settings and the Ctrl+F9 dialog |
| `vsmetal/` | the Metal library |
| `art/`, `docs/` | icon and mockup scripts; images |

## Status

Tested on one Mac: 16" MacBook Pro (M4 Pro), macOS 27, built-in display, with game 1.22.7 and 1.22.8. Metal and upscaling were tested in sessions of up to 30 minutes, with up to 37 mods. Reports from other Macs, external displays and scaled resolutions are very welcome: please include your Mac model, macOS version, display setup, and the `[MacEssentials]` lines from `VintagestoryData/Logs/client-main.log` plus `VintagestoryData/MacDisplay/boot.log`.

## Generative AI disclosure

This mod's code was written largely with generative AI (Anthropic's Claude, through Claude Code), directed, reviewed and play-tested by me. The mod icon was also generated by a script written with AI. The mod adds no AI-made textures, models, sounds or text to the game, and it runs no AI: the upscaler is ordinary shader code.

## License

MIT, see [LICENSE](LICENSE). The release also contains third-party code: see [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).

Not affiliated with Anego Studios. Vintage Story is a trademark of its owners.
