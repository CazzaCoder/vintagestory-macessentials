# Mac Display (beta)

Paste-ready text for the mod page on mods.vintagestory.at. Upload `dist/macdisplay_0.9.2.zip` (built with plain `./build.sh`, never with `DEBUG_AIDS=1`).

- **Summary** (the short line under the title): Proper fullscreen, notch support and Retina for Vintage Story on Apple Silicon Macs. Does nothing on Windows, Linux or Intel Macs.
- **Tags:** Utility, Graphics, QOL (pick whichever of these the site offers). Side: Client. Game version: 1.22.x.
- **Release changelog for 0.9.2:** First public release (beta). If 0.9.1 is already up, upload 0.9.2 as an update with: "Adds the mod icon; fixes mod log lines that contained curly braces."
- **Images:** `docs/before-after.png` (or the two halves, `docs/before-after-before.png` / `-after.png`), `docs/screenshot-retina.jpg`, `docs/screenshot-settings.jpg`. Logo: `art/modicon.png`.
- **Source link:** https://github.com/CazzaCoder/vintagestory-macdisplay

---

**Better fullscreen, the notch and Retina for Vintage Story on Apple Silicon Macs.**

Apple Silicon Macs only. On Windows, Linux and Intel Macs the mod loads and does nothing, so it's safe in a shared modpack.

## What it fixes

The game's normal "Fullscreen" on a Mac switches the display to a low resolution (1920x1200 on a 16" MacBook Pro), so the picture is blurry, stops below the notch, and the game minimises whenever you Cmd-Tab away.

With this mod:

- **Fullscreen uses the whole display**, including the strips either side of the notch, at the display's own resolution. Anything that would sit behind the notch is moved down just below it; everything else (the main menu sidebar, the minimap, other corner HUD) stays at the top of the screen.
- **Cmd-Tab just works.** The game stays where it is; the menu bar and Dock come back for other apps.
- **F11 and Settings → Window mode behave like a normal Mac game:** windowed (a normal resizable Mac window), fullscreen (borderless, whole display), or a macOS fullscreen Space if you prefer. "Fullscreen + Always on top" becomes true exclusive fullscreen at a resolution you pick, and it doesn't minimise either.
- **Retina rendering (optional):** draws at the panel's real resolution, e.g. 3456x2234 instead of 1728x1117. A render-resolution picker lets you trade sharpness for frame rate. Menus, settings and world creation screens are laid out correctly at Retina.
- **External displays:** the mod reads the notch from whichever display the game is on, so a monitor without a notch gets no padding. A "Notch padding" slider lets you set your own amount (Auto, or 0–80 pt).
- **Small vanilla fixes:** the windowed game no longer grows taller by the title bar's height every launch; the Credits screen no longer shows a black box at high GUI scales; "Direct mouse mode" (which doesn't exist on macOS and only causes errors) is switched off.

## Settings

In a world, press **Ctrl+F10** or type `.macdisplay`. Settings are stored per computer in `VintagestoryData/MacDisplay/settings.json`.

## Retina and the "boot layer"

Window modes and the notch work as soon as the mod is installed (from the moment a world loads). Retina rendering, and starting straight into the right mode, need a small piece that runs when the game starts, before any mod normally can:

1. In a world, press Ctrl+F10 and click **Install boot layer**, then restart the game.
2. macOS may ask you to allow Vintage Story to modify apps (System Settings → Privacy & Security → App Management).

What it changes, all inside the game's app folder: it adds `MacDisplay.Boot.dll`, names it in `Vintagestory.runtimeconfig.json` (a standard .NET startup hook), and sets `NSHighResolutionCapable` to true in `Info.plist`. The originals are backed up to `VintagestoryData/MacDisplay/backup/`. It doesn't affect the game's code signature: the signature doesn't cover `Info.plist`, and the game's executable signature fingerprint stays the same.

- **Remove it:** Ctrl+F10 → Remove boot layer, then restart. Or reinstall the game.
- **Turn it off without the game:** create an empty file `VintagestoryData/MacDisplay/disabled`.
- **Game updates** replace those files. If the new version is one this mod was tested on, the mod puts the boot layer back the next time a world loads. Otherwise it tells you in chat and leaves it off.
- **Safety:** if the boot layer can't hook a game version it doesn't recognise, it falls back to the normal 1x picture, and if it can't hook the window at all it removes itself for the next start.

## Known limits (beta)

Tested on one Mac: 16" MacBook Pro (M4 Pro, notch), macOS 27, game 1.22.7, built-in display only. Not yet tested on:

- Macs without a notch, the 14" MacBook Pro, MacBook Air, desktop Macs
- external displays and more than one display
- display scaling other than the default ("More Space" etc.)

If something looks wrong, please report it with your Mac model, macOS version, display setup, and `VintagestoryData/Logs/client-main.log` (lines with `[MacDisplay]`) plus `VintagestoryData/MacDisplay/boot.log` if you installed the boot layer.

Client-side only; not needed on servers.
