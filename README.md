<p align="center">
  <img src="docs/icon.png" width="128" alt="Wally app icon">
</p>

<h1 align="center">Wally</h1>

<p align="center">A small, native wallpaper manager that lives in your Mac's menu bar.</p>

<p align="center">
  <a href="https://github.com/LakshyaSingh/Wally/releases/latest"><b>Download the latest DMG</b></a>
  &nbsp;·&nbsp; macOS 14 or later &nbsp;·&nbsp; Apple silicon and Intel
</p>

<p align="center">
  <img src="docs/screenshot.png" width="900" alt="Wally's wallpaper grid in light and dark mode, and its settings">
</p>

## Features

- **Your own library.** Drop images or folders onto the panel or the menu bar icon, then click one to use it. Drag to reorder.
- **Light and dark wallpapers.** Pick one for each and Wally switches when macOS does, including Auto.
- **Same wallpaper on every Space.** It stays put when you switch Spaces, restart, or quit Wally.
- **Multiple displays.** Show the same picture everywhere, a different one on each display, or one picture spread across all of them.
- **Smart fit.** Auto picks the better fit for each picture, or choose Fill or Extend and set the focus point yourself.
- **Slideshow.** Change wallpaper on a timer, with optional shuffle.
- **Menu bar and glass, per wallpaper.** Wally can remember the menu bar background (macOS 26 or later) and Liquid Glass level (macOS 27) that suit each picture.
- **Keyboard shortcuts.** Next, previous and random, from any app.
- **Private.** No account and no tracking. Wally's code makes no network requests.

## Install

1. Download `Wally-1.0.dmg` from the [latest release](https://github.com/LakshyaSingh/Wally/releases/latest) and open it.
2. Drag **Wally** onto the **Applications** folder.
3. Open Wally from Applications. macOS will block it the first time. See below.
4. Look for Wally's icon in the menu bar. There is no Dock icon.

### The first time you open it

Wally isn't notarized by Apple, which needs a paid developer account, so macOS says it can't verify the app. To allow it:

1. Try to open Wally once, then close the warning.
2. Go to **System Settings › Privacy & Security** and scroll down to **Security**.
3. Click **Open Anyway** next to Wally, then confirm.

You only do this once per download. If you'd rather not, [build it from source](#build-from-source).

## Shortcuts

| Action | Default |
| --- | --- |
| Next wallpaper | <kbd>⌃</kbd> <kbd>⌥</kbd> <kbd>⌘</kbd> <kbd>→</kbd> |
| Previous wallpaper | <kbd>⌃</kbd> <kbd>⌥</kbd> <kbd>⌘</kbd> <kbd>←</kbd> |
| Random wallpaper | <kbd>⌃</kbd> <kbd>⌥</kbd> <kbd>⌘</kbd> <kbd>R</kbd> |

You can change these in Settings.

## Good to know

- **A small helper runs in the background.** It keeps your wallpaper in place after you quit Wally.
- **Wally tidies macOS's wallpaper list.** Changing wallpaper makes macOS store a separate entry for every Space, and these pile up over time. While your Mac is locked, idle or going to sleep, the helper turns "Show on all Spaces" back on, which clears them. This edits a file macOS manages and briefly restarts its wallpaper process.
- **It uses some private macOS features.** The menu bar and Liquid Glass controls have no public API, so a macOS update could break them.
- **It has been tested on macOS 27 on Apple silicon.** Earlier versions and Intel Macs should work but haven't been tested. Please [open an issue](https://github.com/LakshyaSingh/Wally/issues) if something is off.

## Uninstall

Quit Wally, then run this in Terminal to stop the helper and remove its startup file:

```bash
launchctl bootout gui/$(id -u)/local.wally.helper; rm -f ~/Library/LaunchAgents/local.wally.helper.plist
```

Then move Wally from Applications to the Trash. Your wallpaper library is in `~/Library/Application Support/Wally`. Delete that folder too if you don't want to keep it.

## Build from source

You need Xcode 26 or later.

```bash
git clone https://github.com/LakshyaSingh/Wally.git
cd Wally
./build.sh
```

This builds Wally and installs it to `/Applications`, replacing any copy already there. To make the DMG without installing anything, run `./build.sh --dmg`.

## License

[MIT](LICENSE)
