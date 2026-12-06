<p align="center"><img src="art/modicon.png" width="160" alt="Mac Display icon"></p>

# Mac Display for Vintage Story (beta)

Proper fullscreen, notch support and Retina rendering for Vintage Story on **Apple Silicon Macs**. On Windows, Linux and Intel Macs the mod loads and does nothing, so it's safe in a shared modpack.

![Before and after on a 16" MacBook Pro](docs/before-after.png)

## What it fixes

The game's "Fullscreen" on a Mac switches the display to a low resolution (1920x1200 on a 16" MacBook Pro), so the picture is blurry, stops below the notch, and the game minimises whenever you Cmd-Tab away.

- **Fullscreen uses the whole display**, including the strips either side of the notch, at the display's own resolution. Only dialogs that would sit behind the notch are moved down; the main menu sidebar, minimap and other corner HUD stay at the top.
- **Cmd-Tab just works**: the game stays put and the menu bar and Dock come back for other apps.
- **Window modes like a normal Mac game**: windowed, borderless fullscreen, a macOS fullscreen Space, or true exclusive fullscreen at a resolution you pick ("Fullscreen + Always on top").
- **Retina rendering (optional)** at the panel's real resolution, with a render-resolution picker to trade sharpness for frame rate. Menus, settings and world creation screens are laid out correctly at Retina.
- **External displays**: the notch is read from whichever display the game is on; a "Notch padding" slider lets you override it.
- **Vanilla fixes**: the windowed game no longer grows by the title bar's height every launch; the Credits screen no longer shows a black box at high GUI scales; "Direct mouse mode" (unsupported on macOS) is switched off.

![The Mac Display settings dialog at Retina](docs/screenshot-settings.jpg)

Settings: in a world, press **Ctrl+F10** or type `.macdisplay`. They're stored per computer in `VintagestoryData/MacDisplay/settings.json`.

Download from the [Vintage Story mod database](https://mods.vintagestory.at/) (search "Mac Display") and drop the zip into `VintagestoryData/Mods`.

## The boot layer (needed for Retina)

Window modes and the notch work as soon as the mod is installed. Retina rendering, and starting straight into the right mode, need code that runs before any mod normally can. In a world, press Ctrl+F10 → **Install boot layer**, then restart the game. It:

- copies `MacDisplay.Boot.dll` into the game's app folder and names it in `Vintagestory.runtimeconfig.json` as a .NET startup hook;
- sets `NSHighResolutionCapable` to true in `Info.plist`.

Originals are backed up to `VintagestoryData/MacDisplay/backup/`. Remove it from the same dialog, by reinstalling the game, or turn it off with an empty file `VintagestoryData/MacDisplay/disabled`. On game versions it wasn't tested on, Retina stays off; if it can't hook the window at all it removes itself.

## Building

Requirements: an Apple Silicon Mac, Vintage Story installed at `/Applications/Vintage Story.app`, and the .NET SDK (8 or later; the build references the game's .NET 10 runtime assemblies).

```bash
./build.sh                # release: dist/macdisplay_<version>.zip
DEBUG_AIDS=1 ./build.sh   # adds test aids (never release this build)
```

Override paths with `-p:VSPath=...` / `-p:NetRuntime=...` (see `Directory.Build.props`).

### Test aids (DEBUG_AIDS builds only)

Inert unless their trigger files exist in `<data>/MacDisplay/`:

- `debug-capture`: saves the displayed frame (front buffer) as BMP after mode changes and on script `capture` steps;
- `debug-menu-script`: a main-menu tour (every menu, settings tab and world-creation screen) for layout checks at Retina and 1x;
- `debug-script`: scripted in-world steps (window modes, F11, Cmd-Tab, frame timing, test dialogs, camera turns);
- `debug-worldgen.json`: seed and worldgen overrides for new benchmark worlds;
- `MACDISPLAY_VANILLA=1`: the mod changes nothing (for "before" screenshots).

Run against a separate data folder: `open -a "Vintage Story" --args --dataPath <dir>`.

## Layout

| Path | What |
|---|---|
| `src/Boot.cs` | .NET startup hook entry; safety gates |
| `src/Core.cs` | window modes, Retina scale, notch safe area |
| `src/Patches.cs` | Harmony patches and transpilers |
| `src/CreditsFix.cs` | splits the over-tall Credits texture |
| `src/SettingsDialog.cs` | the Ctrl+F10 dialog |
| `src/Installer.cs` | installs/removes the boot layer |
| `art/` | icon, its generator script, and the before/after mockup script |
| `docs/` | screenshots |

## Status

Beta. Tested on one Mac: 16" MacBook Pro (M4 Pro), macOS 27, Vintage Story 1.22.7, built-in display. Reports from other Macs, external displays and scaled resolutions are very welcome: please include your Mac model, macOS version, display setup, and the `[MacDisplay]` lines from `VintagestoryData/Logs/client-main.log` plus `VintagestoryData/MacDisplay/boot.log`.

Not affiliated with Anego Studios. Vintage Story is a trademark of its owners.

## License

MIT, see [LICENSE](LICENSE).
