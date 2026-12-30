# Lenscap

Lenscap is a native macOS menu bar app for screenshots and screen recordings. Press **Control + Shift + 1** to pick a capture mode, then annotate, copy, save, or pin the result without leaving your current app.

- **Capture:** Select an area, a window, or the whole screen. Stitch a scrolling page into one image or extract text with Vision OCR.
- **Annotate:** Add arrows, text, numbered steps, and highlights. Blur or pixelate details and save an editable `.lenscap` project.
- **Record:** Make a video or GIF with optional microphone, webcam, click, and keystroke overlays. Trim the result in the video editor.
- **Share:** Copy to the clipboard or configure your own HTTP endpoint or S3-compatible bucket. Uploads are off by default. Upload secrets are stored in the macOS Keychain.

## Build and run

Requires macOS 15 or later and Xcode with a macOS 15 or newer SDK. Lenscap uses Swift Package Manager and Apple frameworks, with no third-party package dependencies.

```sh
git clone https://github.com/time-attack/Lenscap.git
cd Lenscap
bash build.sh
open build/Lenscap.app
```

The script builds and verifies a locally signed app. It does not replace anything in `/Applications`. To install, drag `build/Lenscap.app` to Applications before opening it. To use your own signing identity, run `IDENTITY="Your signing identity" bash build.sh` instead. With the default ad hoc signature, macOS may ask for permissions again after a rebuild.

Allow Lenscap in **System Settings > Privacy & Security > Screen & System Audio Recording**, then quit and reopen it if prompted. Camera and microphone access are only needed for those recording options. The keystroke overlay requires Accessibility access.

## Shortcuts

Hold **Control + Shift** and press one of these keys. Change the defaults in **Settings > Shortcuts**.

| Key | Action | Key | Action |
| --- | --- | --- | --- |
| 1 | All-in-One | 6 | Scrolling capture |
| 2 | Area | 7 | Extract text |
| 3 | Full screen | 8 | Record video |
| 4 | Window | 9 | Record GIF |
| 5 | Previous area | 0 | Timed capture |

## Development

The Swift sources are in `Sources/Lenscap`. `Core` handles capture and output, `App` manages the menu bar and shortcuts, and `Annotate`, `Recording`, and `Extras` contain the editors and capture tools.

Run both checks after building. The editor checks open temporary windows and require a graphical macOS session.

```sh
.build/release/Lenscap --selftest
.build/release/Lenscap --selftest-editor
```

## License

[MIT](LICENSE) © 2026 Sina Matian
