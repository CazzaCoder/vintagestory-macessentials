# Mac Essentials: mod page

Paste-ready text for the existing page on mods.vintagestory.at (mod ID `macdisplay`, asset 84158). Upload the release zip `macessentials_0.11.2.zip` as a new release on that page; the mod ID inside is still `macdisplay`, so the site accepts it as an update. Never upload a build made with `DEBUG_AIDS=1`.

**Page settings to change:**
- **Name:** Mac Essentials
- **URL alias:** `macessentials` (optional; the old `/macdisplay` link stops working if you change it, but `/show/mod/84158` always works)
- **Summary** (the short line under the title, 100 characters max; this is 97): Fullscreen, notch, Retina and performance fixes for Apple silicon Macs, plus upscaling and Metal.
- **Tags:** Graphics, Accessibility, plus Utility / QOL / Performance if the site offers them. Side: Client. Game version: 1.22.x.
- **Logo:** `docs/logo-480.png` (480x480, the new icon; upload it as a screenshot, then pick it as the logo).
- **Screenshots** (in this order): `docs/before-after.png`; `docs/settings-performance.png`; from the release images: `3-advanced-performance-fixes.png`, `4-waterfall-before-after.png`, `5-native-vs-balanced-upscaling.png`; then `docs/screenshot-retina.jpg`.
- **Source link:** https://github.com/CazzaCoder/vintagestory-macessentials

**Release changelog for 0.11.2:**
> - **Upscaling stays on when another mod changes the game's final shader** (a mod that removes the frost or damage
>   vignette, for example). The game draws the changed effect itself, and the log names what was changed. In 0.11.1,
>   upscaling was unavailable with such a mod.
>
> Nothing else changed. Your settings are kept. Mac Essentials updates its boot layer when you load a world and asks for
> one restart.

**Release changelog for 0.11.1:**
> **Faster, and smoother.** All on an M4 Pro at native 3456x2234, view distance 256:
>
> - **Performance fixes, on by default:** eight render savings that draw the same picture with less GPU work, on top
>   of the earlier fixes. 51.9 → 66.0 fps (+27%) on Apple's OpenGL; 70.5 → 97.8 fps with a 37-mod pack. One switch
>   turns them all on or off; Advanced lists each one.
> - **Fewer hitches:** the game's long garbage-collection pauses (up to 140 ms) are cut to about 16 ms, when the
>   boot layer is installed. Over a test run of standing, flying and entering a world, the worst frame went
>   138 → 24 ms on OpenGL and 37 → 22 ms on Metal, and frames over 25 ms went to zero.
> - **Dark bars on waterfalls fixed.** The game drew water depth at a quarter of the screen size; the mod draws it
>   at full size. Costs under 0.5% of frame rate.
> - **Upscaling (optional, off by default):** draws fewer pixels and rebuilds a full-size picture from several
>   frames. Presets: Quality 75%, Balanced 62%, Performance 50%, and Auto, which aims at your display's refresh rate.
>   If your frame rate stays low for a minute, one chat line offers to turn it on; it never turns itself on.
> - **Metal renderer (experimental, off by default):** draws through Apple's Metal instead of Apple's OpenGL, with
>   the same picture. 66.0 → 96.3 fps at native in our test; 128.7 fps with Balanced upscaling. Tested on one Mac,
>   in sessions of minutes, not hours. If it fails to start it falls back to OpenGL by itself.
> - **Safe quit:** quitting by Ctrl-C or logout no longer crashes the game during shutdown.
> - **Accessibility tab:** mouse and scroll fixes, and an option that lets game keys (Ctrl, Shift with movement keys)
>   win over macOS shortcuts.
> - **Mod update messages:** on joining a world, one chat line per installed mod that has a newer version, with a
>   link. Can be turned off.
> - **Settings dialog reorganised** into four tabs: Display, Performance, Accessibility, General. Still Ctrl+F9.
> - **The boot layer installs itself** on the first world load (Retina, shorter pauses, safe quit and Metal need it), with
>   one chat line, a Remove link that puts the game's files back exactly, and a switch on the General tab to turn it off.
> - **Works on game 1.22.7 and 1.22.8.** After a later game update, any render saving whose game code changed
>   switches itself off, and one chat line says so.
> - **Intel game build on Apple silicon:** if you run the Intel version of Vintage Story through Rosetta, one chat line
>   says so and how to get the Apple silicon build (Mac Essentials stays off there).
>
> With everything switched off the mod behaves exactly like 0.10.2.
>
> 0.11.0 was withdrawn and rebuilt: the file is the same mod without build paths, with third-party notices included.

---

<!-- ===== COPY FROM HERE (mod page description: replaces all of the old text) ===== -->

**Fixes and speed-ups for Vintage Story on Apple silicon Macs: proper fullscreen, the notch, Retina, faster and smoother rendering, optional upscaling and an experimental Metal renderer.**

Apple silicon Macs only. On Windows, Linux and Intel Macs the mod loads and does nothing, so it's safe in a shared modpack. (Called Mac Display up to 0.9.2.)

## Install

1. **Use the Apple silicon build of the game.** The default Mac download on the account page is the Intel build, which runs through Rosetta: slower, and Mac Essentials stays off there. On your [account page](https://account.vintagestory.at/), click **Show all available downloads** and pick the latest version's **Apple silicon** build. If you start the Intel build anyway, the mod says so in chat once per world, with the same steps.
2. Put the zip in your `Mods` folder as usual and load a world.
3. The mod installs its boot layer by itself (see "The boot layer" below) and asks you to restart the game once. After the restart everything is on.

## Display

The game's normal "Fullscreen" on a Mac switches the display to a low resolution (1920x1200 on a 16" MacBook Pro), so the picture is blurry, stops below the notch, and the game minimises whenever you Cmd-Tab away.

With this mod:

- **Fullscreen uses the whole display**, including the strips either side of the notch, at the display's own resolution. Anything that would sit behind the notch is moved down just below it; everything else (the main menu sidebar, the minimap, other corner HUD) stays at the top of the screen.
- **Cmd-Tab just works.** The game stays where it is; the menu bar and Dock come back for other apps.
- **F11 and Settings → Window mode behave like a normal Mac game:** windowed (a normal resizable Mac window), fullscreen (borderless, whole display), or a macOS fullscreen Space if you prefer. "Fullscreen + Always on top" becomes true exclusive fullscreen at a resolution you pick, and it doesn't minimise either.
- **Retina rendering:** draws at the panel's real resolution, e.g. 3456x2234 instead of 1728x1117 (needs the boot layer). A render-resolution picker lets you trade sharpness for frame rate. Menus, settings and world creation screens are laid out correctly at Retina.
- **External displays:** the mod reads the notch from whichever display the game is on, so a monitor without a notch gets no padding. A "Notch padding" slider lets you set your own amount (Auto, or 0–80 pt).

## Performance

macOS runs OpenGL on top of Metal, and Apple's driver is slow in places where Windows and Linux drivers aren't. The mod works around that. Everything here sits under one switch, **Performance fixes** (on by default), and each fix has its own switch under Advanced.

- **Same picture, less work.** Faster animated creatures and chunk loading, lighter terrain shaders, and eight savings in how the frame is put together (see-through surfaces, ambient occlusion, bloom, shadow edges, clouds). None of them lowers a graphics setting.
- **Shaders macOS rejects** (aurora, a sun and moon shader with SSAO on, the mechanical-power gears, and the same in other mods) are repaired and loaded, which also stops an OpenGL error being logged every frame.
- **Shorter pauses.** The game's garbage collector pauses the game for up to 140 ms at a time while terrain loads. With the boot layer installed, the mod caps those pauses at about 16 ms (from the next start after it is turned on).
- **Clean edges on falling water.** Removes the dark bars that fade in and out along waterfalls.

Measured on a 16" MacBook Pro (M4 Pro) at native 3456x2234, view distance 256, clear sky, standing still (average fps / 1% low fps):

- **Without the mod's fixes:** 52 / 47
- **Performance fixes (default):** 66 / 58
- **+ Metal renderer (experimental):** 96 / 89
- **+ Metal and Balanced upscaling:** 129 / 116
- **+ Metal and Performance upscaling:** 150 / 136

With a 37-mod pack: 70.5 → 97.8 fps with the fixes alone. In a test run of standing, flying and entering a world, the worst frame went from 138 to 24 ms on OpenGL and no frame took longer than 25 ms. Your gain depends on your Mac, settings and mods.

## Upscaling (optional, off by default)

The game draws fewer pixels and the mod rebuilds a full-size picture from several frames, then sharpens it to match native contrast. Presets: **Quality (75%)**, **Balanced (62%)**, **Performance (50%)**, or **Auto**, which follows your display's refresh rate and goes back to full native whenever native is fast enough. Distant detail gets a little softer, most at 50%. If your frame rate stays low for a minute, the mod suggests it once in chat; it never switches it on for you.

## Metal renderer (experimental, off by default)

Draws the game through Apple's Metal instead of Apple's OpenGL. The picture is the same; in our tests it was 45–50% faster at native and frame times were steadier. It needs the boot layer and applies after a restart. It has been tested on one Mac in sessions of up to 30 minutes, with up to 37 mods. If it fails it falls back to OpenGL, tells you in chat, and turns itself off after two failed sessions in a row. Please report what you see.

## Accessibility

- **Mouse and scroll fixes:** the camera no longer jumps when a menu closes, and the cursor behaves after Cmd-Tab.
- **Game keys beat macOS shortcuts:** Ctrl and Shift combined with movement keys reach the game instead of macOS.

## Small fixes

- **Safe quit:** quitting by Ctrl-C or logging out no longer crashes the game while it shuts down (with the boot layer).
- **Mod update messages:** when you join a world, one chat line per installed mod that has a newer version on the mod DB, with a link to its page. Can be turned off (General tab).
- The windowed game no longer grows taller by the title bar's height every launch; the Credits screen no longer shows a black box at high GUI scales; "Direct mouse mode" (which doesn't exist on macOS and only causes errors) is switched off. Config lib's settings window (and other VSImGui windows) draw fully at Retina.

## The boot layer (installed automatically)

**Mac Essentials installs a small boot layer into the game's app folder by itself**, the first time you load a world with the mod, and tells you in chat. Retina, the shorter pauses, safe quit and the Metal renderer need it, because they have to start before any mod normally can. Restart the game once afterwards.

- **What it changes, all inside the game's app folder:** it adds `MacDisplay.Boot.dll`, names it in `Vintagestory.runtimeconfig.json` (a standard .NET startup hook), and turns on Retina (`NSHighResolutionCapable`) in `Info.plist`. With the shorter pauses on, it also adds one garbage-collector setting to `Vintagestory.runtimeconfig.json`. The original files are kept in `VintagestoryData/MacDisplay/backup/`. It doesn't affect the game's code signature.
- **macOS may ask for permission** to let Vintage Story modify apps. If macOS blocks it, chat says so and points to System Settings → Privacy & Security → App Management: allow Vintage Story there, then click **Install boot layer** in that chat line or in Ctrl+F9 → General.
- **Remove it:** the **Remove** link in that chat line, or Ctrl+F9 → General → Remove boot layer, then restart. The game's files are put back exactly as they were, and it is not installed again by itself. Reinstalling the game also removes it.
- **Turn the automatic install off:** Ctrl+F9 → General → "Install the boot layer automatically" (then only the Install button installs it), or create an empty file `VintagestoryData/MacDisplay/disabled`, which also keeps an installed boot layer from doing anything at the next start.
- **Game updates** replace those files. If the new version is one this mod was tested on, the mod puts the boot layer back the next time a world loads. Otherwise it tells you in chat and leaves it off.
- **Safety:** if the boot layer can't hook a game version it doesn't recognise, it falls back to the normal 1x picture, and if it can't hook the window at all it removes itself, says so once, and isn't installed again by itself.

## Settings and commands

- **Ctrl+F9** or `.macessentials`: the settings, in four tabs (Display, Performance, Accessibility, General). Settings are stored per computer in `VintagestoryData/MacDisplay/settings.json` (the folder keeps the mod's old name).
- `.modupdates`: check the mod DB for mod updates now.
- `.mefx on`, `.mefx off`, `.mefx stats`: upscaling from chat. `.mefx ab` compares upscaled and native side by side (`.mefx ab off` ends it).
- `.merender <name> on` or `off`: one render saving for this session only.
- **Everything off:** Performance fixes off and Upscaling Off (Performance tab), Metal off, both Accessibility switches off. The mod then behaves like 0.10.2.

## Known limits

- Tested on one Mac: 16" MacBook Pro (M4 Pro, notch), macOS 27, built-in display. Not yet tested on Macs without a notch, the 14" MacBook Pro, MacBook Air, desktop Macs, external or multiple displays, or display scaling other than the default.
- Metal and upscaling are tested on that Mac only, in sessions of up to 30 minutes.
- On Metal in a small window, macOS holds some frames back, so frame-time graphs look less even than in fullscreen. The game runs well above the display's refresh rate there, so it isn't visible.
- Switching upscaling on or off reloads shaders: about half a second on OpenGL.
- The game's own memory use grows each time you re-enter a world; that is the game, on any renderer.
- If the game crashes, macOS shortcuts that the mod had paused stay off until you start the game again or log out.
- After updating from 0.10.x, the new boot layer (safe quit, the shorter pauses, Metal) takes effect from the second start.

If something looks wrong, please report it with your Mac model, macOS version, display setup, and `VintagestoryData/Logs/client-main.log` (lines with `[MacEssentials]`) plus `VintagestoryData/MacDisplay/boot.log`.

## Compatibility

Game 1.22.x, tested on 1.22.7 and 1.22.8 (the frame rates were measured on 1.22.7). Client-side only; not needed on servers, and safe to have in a modpack that Windows and Linux players use.

## Generative AI disclosure

This mod's code was written largely with generative AI (Anthropic's Claude, through Claude Code), directed, reviewed and play-tested by me. The mod icon was also generated by a script written with AI. The mod adds no AI-made textures, models, sounds or text to the game, and it runs no AI: the upscaler is the mod's own hand-written shader code. Its only network request is the optional mod update check to the mod DB.

Source: [github.com/CazzaCoder/vintagestory-macessentials](https://github.com/CazzaCoder/vintagestory-macessentials)

<!-- ===== COPY TO HERE ===== -->
