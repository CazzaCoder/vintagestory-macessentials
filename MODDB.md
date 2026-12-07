# Mac Essentials (beta): mod page

Paste-ready text for the existing page on mods.vintagestory.at (currently titled "MacDisplay", mod ID `macdisplay`, asset 84158). Upload `dist/macessentials_0.10.1.zip` as a new release on that page; the mod ID inside is still `macdisplay`, so the site accepts it as an update. Build it with plain `./build.sh`, never with `DEBUG_AIDS=1`.

**Page settings to change:**
- **Name:** Mac Essentials
- **URL alias:** `macessentials` (optional; the old `/macdisplay` link stops working if you change it, but `/show/mod/84158` always works)
- **Summary** (the short line under the title): Fullscreen, notch, Retina and performance fixes for Vintage Story on Apple Silicon Macs. Does nothing on Windows, Linux or Intel Macs.
- **Tags:** Graphics, Accessibility (as now), plus Utility / QOL / Performance if the site offers them. Side: Client. Game version: 1.22.x.
- **Logo:** `docs/logo-480.png` (480x480; upload it as a screenshot, then pick it as the logo).
- **Screenshots:** `docs/before-after.png` (or the halves `docs/before-after-before.png` and `-after.png`), `docs/screenshot-retina.jpg`, `docs/screenshot-settings.jpg`. All fit within 1920x1080.
- **Source link:** https://github.com/CazzaCoder/vintagestory-macessentials

**Release changelog for 0.10.1:**
> Lighter terrain shaders: 15 values the terrain shaders passed per vertex are now rebuilt per pixel, with the same picture and about 8% more fps when the GPU is the limit below native resolution (+2% at native Retina). Settings key moved to **Ctrl+F9**: Ctrl+F10 was already the game's Tick Profiler, so it never opened the settings. Config lib (and other VSImGui windows) now draw fully at Retina instead of a thin strip. Tested with a 33-mod pack.

**Release changelog for 0.10.0** (if 0.10.0 was never uploaded, paste this under the 0.10.1 text):
> Renamed to Mac Essentials (same mod ID, settings carry over). New: faster animated creatures and chunk loading on Apple's OpenGL (80 → 116 fps in a CPU-bound test on an M4 Pro), and repairs for three game shaders macOS refuses to load, which also stops an OpenGL error being logged every frame. Each fix has a switch in the settings dialog under Performance and fixes. The chat command is now `.macessentials` (`.macdisplay` still works).

---

**Fixes and speed-ups for Vintage Story on Apple Silicon Macs: proper fullscreen, the notch, Retina, and faster rendering on Apple's OpenGL.**

Apple Silicon Macs only. On Windows, Linux and Intel Macs the mod loads and does nothing, so it's safe in a shared modpack. (Called Mac Display up to 0.9.2.)

## Display

The game's normal "Fullscreen" on a Mac switches the display to a low resolution (1920x1200 on a 16" MacBook Pro), so the picture is blurry, stops below the notch, and the game minimises whenever you Cmd-Tab away.

With this mod:

- **Fullscreen uses the whole display**, including the strips either side of the notch, at the display's own resolution. Anything that would sit behind the notch is moved down just below it; everything else (the main menu sidebar, the minimap, other corner HUD) stays at the top of the screen.
- **Cmd-Tab just works.** The game stays where it is; the menu bar and Dock come back for other apps.
- **F11 and Settings → Window mode behave like a normal Mac game:** windowed (a normal resizable Mac window), fullscreen (borderless, whole display), or a macOS fullscreen Space if you prefer. "Fullscreen + Always on top" becomes true exclusive fullscreen at a resolution you pick, and it doesn't minimise either.
- **Retina rendering (optional):** draws at the panel's real resolution, e.g. 3456x2234 instead of 1728x1117. A render-resolution picker lets you trade sharpness for frame rate. Menus, settings and world creation screens are laid out correctly at Retina.
- **External displays:** the mod reads the notch from whichever display the game is on, so a monitor without a notch gets no padding. A "Notch padding" slider lets you set your own amount (Auto, or 0–80 pt).

## Performance

macOS runs OpenGL on top of Metal, and Apple's driver stalls in places where Windows and Linux drivers don't. The mod works around the biggest ones:

- **Faster animated creatures.** Every animated creature updates the same GPU buffer right before it's drawn, and on a Mac each of those updates made the driver stop and wait. The mod replaces the buffer whole instead, which the driver handles without waiting.
- **Faster chunk loading.** New terrain is written straight into the chunk buffers, the way the game already does on Windows and Linux, instead of through a call that stalls on macOS. This mostly helps the stutter while terrain streams in.
- **Shaders macOS rejects.** Apple's OpenGL refuses three of the game's shaders (aurora, a sun and moon shader with SSAO on, and the mechanical-power gears) that other drivers accept, and the game then logs an OpenGL error every frame. The mod patches and loads them. This works for other mods' shaders too.
- **Lighter terrain shaders.** The terrain shaders hand 48 values per vertex to the pixel stage, and Apple's GPUs write every one of them to memory. 15 of them are simple to rebuild per pixel instead (fog colour, camera and shadow-map positions, the SSAO normal), so the mod does that. The picture is the same; the terrain pass's vertex work drops from about 7.0 to 5.7 ms a frame. Shaders that other mods have edited are left alone.

Measured on a 16" MacBook Pro (M4 Pro), view distance 256, standing near animals:
- at 1728x1117 render resolution: 80 → 116 fps;
- at native 3456x2234: 44 → 51.5 fps.

The lighter terrain shaders add about 8% at 1728x1117 when the GPU is the limit and 2% at native. With a 33-mod pack (TerraPrety, Farseer, Primitive Survival, Expanded Foods and more): 60 → 99 fps at 1728x1117 and 37.5 → 48 fps at native, all fixes off vs on.

Your gain depends on your Mac, settings, mods and how many creatures are around. Each fix can be switched off under Ctrl+F9 → Performance and fixes.

## Small fixes

The windowed game no longer grows taller by the title bar's height every launch; the Credits screen no longer shows a black box at high GUI scales; "Direct mouse mode" (which doesn't exist on macOS and only causes errors) is switched off. Config lib's settings window (and other VSImGui windows) draw fully at Retina.

## Settings

In a world, press **Ctrl+F9** or type `.macessentials`. Settings are stored per computer in `VintagestoryData/MacDisplay/settings.json` (the folder keeps the mod's old name).

## Retina and the "boot layer"

Window modes, the notch and the performance fixes work as soon as the mod is installed (from the moment a world loads). Retina rendering, and starting straight into the right mode, need a small piece that runs when the game starts, before any mod normally can:

1. In a world, press Ctrl+F9 and click **Install boot layer**, then restart the game.
2. macOS may ask you to allow Vintage Story to modify apps (System Settings → Privacy & Security → App Management).

What it changes, all inside the game's app folder: it adds `MacDisplay.Boot.dll`, names it in `Vintagestory.runtimeconfig.json` (a standard .NET startup hook), and sets `NSHighResolutionCapable` to true in `Info.plist`. The originals are backed up to `VintagestoryData/MacDisplay/backup/`. It doesn't affect the game's code signature: the signature doesn't cover `Info.plist`, and the game's executable signature fingerprint stays the same.

- **Remove it:** Ctrl+F9 → Remove boot layer, then restart. Or reinstall the game.
- **Turn it off without the game:** create an empty file `VintagestoryData/MacDisplay/disabled`.
- **Game updates** replace those files. If the new version is one this mod was tested on, the mod puts the boot layer back the next time a world loads. Otherwise it tells you in chat and leaves it off.
- **Safety:** if the boot layer can't hook a game version it doesn't recognise, it falls back to the normal 1x picture, and if it can't hook the window at all it removes itself for the next start.

## Known limits (beta)

Tested on one Mac: 16" MacBook Pro (M4 Pro, notch), macOS 27, game 1.22.7, built-in display only. Not yet tested on:

- Macs without a notch, the 14" MacBook Pro, MacBook Air, desktop Macs
- external displays and more than one display
- display scaling other than the default ("More Space" etc.)

If something looks wrong, please report it with your Mac model, macOS version, display setup, and `VintagestoryData/Logs/client-main.log` (lines with `[MacEssentials]`) plus `VintagestoryData/MacDisplay/boot.log` if you installed the boot layer.

Client-side only; not needed on servers.
