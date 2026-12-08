<p align="center"><img src="Resources/AppIcon.png" width="160" alt="Snapped icon"></p>

# Snapped

A lightweight macOS menu bar app that replaces the built-in screenshot tool.

- **Screenshots and screen recordings of a selected area** – no floating thumbnail, no delay.
- **Saved straight to your folder and copied to the clipboard** – the clipboard always gets a lossless PNG.
- **Small files, same quality, open anywhere** – screenshots are saved as JPEG, recordings are re-encoded to
  MP4 / H.264 (~3× smaller); both measured at SSIM ≥ 0.996, i.e. visually identical. PNG / HEIC / AVIF can be picked
  in Settings. A small indicator in a screen corner (configurable) shows saving and compression progress.
- **Featherweight** – 4 MB app, 12 MB of memory and 0 % CPU while idle ([numbers](#performance)).
- **History window** – thumbnail grid; double-click to open, ⌘C to copy, Delete to move to Trash, drag into any app.

<p align="center"><img src="docs/toolbar.png" width="620" alt="Capture toolbar"></p>

## Screenshots

<table>
  <tr>
    <td width="50%"><img src="docs/settings-general.png" alt="Settings – General"></td>
    <td width="50%"><img src="docs/settings-shortcuts.png" alt="Settings – Shortcuts"></td>
  </tr>
  <tr>
    <td align="center">Settings – everything in four short tabs</td>
    <td align="center">Map ⌘⇧3/4/5 (and Print Screen) to any action</td>
  </tr>
  <tr>
    <td width="50%"><img src="docs/settings-recording.png" alt="Settings – Recording"></td>
    <td width="50%" align="center"><img src="docs/progress.png" width="320" alt="Progress indicator"></td>
  </tr>
  <tr>
    <td align="center">Recording options: frame rate, compression, clicks, audio</td>
    <td align="center">Progress indicator in a screen corner while saving and compressing</td>
  </tr>
</table>

## Download

Grab the latest signed & notarized `.dmg` from [Releases](https://github.com/whoyoux/Snapped/releases). Requires macOS 15 or later.

## Capture toolbar

Click the menu bar icon (or press ⌘⇧5 by default) to open a floating toolbar, just like the macOS Screenshot app:

**Full Screen · Window · Area** (screenshot) | **Record Screen · Record Area** | **Options** (save folder, clipboard, sounds, mouse pointer, microphone, system audio, frame rate).

Right-click (or ⌥/⌃-click) the menu bar icon for the classic menu: recent captures, history, folder, settings, quit.

## Updates

**Check for Updates…** (menu bar right-click menu, toolbar *Options*, or Settings) looks up the latest
[GitHub Release](https://github.com/whoyoux/Snapped/releases). If a newer version exists, click **Update**:
the app downloads the release ZIP, verifies it is signed by the same Developer ID team, replaces itself and relaunches.
It also checks automatically once a day (can be turned off in Settings).

## Shortcuts

| Shortcut | Action |
|---|---|
| ⌘⇧4 | Capture a selected area (Space = window mode, Esc = cancel) |
| ⌘⇧3 | Capture the full screen (the one under the cursor) |
| ⌘⇧5 | Show the capture toolbar; while recording: stop |

Each shortcut can be mapped to any action in **Settings → Shortcuts** (capture area / full screen / window,
capture toolbar, record area / full screen, or nothing). Tip: the Print Screen key on many keyboards sends ⌘⇧4 – map
⌘⇧4 to *Show Capture Toolbar* to get the toolbar from Print Screen.

While recording, the area gets a red dashed border with a **Stop** button and timer below it (neither shows up in the video). The elapsed time is also shown in the menu bar – click it to stop.

## First launch

1. **Settings → About → Screen Recording → Grant…** – without it, captures only show the wallpaper.
2. **Settings → Shortcuts → Take Over** – disables the system ⌘⇧3/4/5 so they reach this app
   (**Give Back to macOS** reverts it). A log out / log in may be needed.

## Settings

- output folder (default `~/Pictures/Screenshots`), screenshot format (JPEG / PNG / HEIC / AVIF), recording compression, progress indicator corner, auto-copy to clipboard, sounds, history length
- recording: 30/60 fps, cursor, mouse clicks (on by default), system audio, microphone
- launch at login (on by default)

## Performance

Snapped is a native Swift app with no third-party dependencies. It sits in the menu bar doing nothing until you
press a shortcut: no timers, no polling, no background work.

Measured on an Apple M1 Mac, macOS 27.2, version 1.0.0:

| | |
|---|---|
| App size | **4.1 MB** (universal binary 3 MB, of which ~1.2 MB is the icon) |
| Launch | **~0.15 s** from `open` to running |
| Memory when idle | **12 MB** (physical footprint, the number Activity Monitor shows) |
| CPU when idle | **0.0 %** (0.00 s of CPU time over 2 minutes) |
| Wakeups when idle | **0 / s** |
| Threads when idle | 3 |
| Saving a screenshot (3584 × 2084, PNG → JPEG) | **~50 ms**, ~90 MB briefly while encoding, freed right after |
| Compressing a recording (12.5 s, 3360 × 2100 @ 60 fps) | **5.7 s** (~2× faster than real time), 0.6 s of CPU time, 11 MB peak memory: encoding runs on the Mac's hardware video engine |
| Recording size after compression | 12.4 MB → **3.9 MB** (SSIM 0.997, visually identical) |
| Screenshot size | PNG 985 KB → JPEG **597 KB** (SSIM 0.997) |

How it was measured: `footprint <pid>` for memory, `ps -o time` before/after and `top -stats cpu,idlew,power` for idle CPU and
wakeups, `/usr/bin/time -l` around the app's own `Compressor` code for saving and compression, and `ffmpeg -lavfi ssim` for quality.

## Building from source

Requires Xcode 16+ (Swift 6 toolchain).

```sh
./build.sh             # universal build → build/Snapped.app
./build.sh --install   # also installs to ~/Applications and launches it
```

`build.sh` signs with the first *Developer ID Application* certificate in your keychain (hardened runtime), or ad-hoc if there is none.

Notarized DMG/ZIP locally:

```sh
xcrun notarytool store-credentials notary --apple-id … --team-id … --password …
./build.sh && NOTARY_PROFILE=notary scripts/release.sh   # → dist/
```

## Releases (GitHub Actions)

Push a tag and the **Release** workflow builds, signs, notarizes and publishes a GitHub Release with the DMG and ZIP:

```sh
git tag v0.2.0 && git push origin v0.2.0
```

Required repository secrets: `MACOS_CERTIFICATE` (base64 .p12), `MACOS_CERTIFICATE_PWD`, `KEYCHAIN_PASSWORD`,
`APPLE_ID`, `APPLE_TEAM_ID`, `APPLE_APP_PASSWORD` (app-specific password).


## How it works

- Screenshots: `/usr/sbin/screencapture -i` (no thumbnail), written directly to the output folder.
- Recordings: custom area-selection overlay + ScreenCaptureKit (`SCStream` with `sourceRect` and `SCRecordingOutput` → H.264 `.mp4`).
- Global shortcuts: Carbon `RegisterEventHotKey` (no Accessibility permission needed).
