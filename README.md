<div align="center">
  <a href="https://shelf-website-ecru.vercel.app/"><img src="assets/shelf-app-icon.svg" width="112" height="112" alt="Shelf app icon"></a>
  <h1>Shelf</h1>
  <p><strong>Drag. Shake. Shelf.</strong></p>
  <p>A temporary home for your files, right when you need it.</p>
  <p>
    <a href="https://github.com/knxxy205/Shelf/releases/tag/v0.1.6"><img src="https://img.shields.io/badge/version-0.1.6-294d54?style=flat-square" alt="Version 0.1.6"></a>
    <img src="https://img.shields.io/badge/macOS-14%2B-1d1d1f?style=flat-square" alt="Requires macOS 14 or later">
    <img src="https://img.shields.io/badge/build-Universal-294d54?style=flat-square" alt="Intel and Apple Silicon">
    <img src="https://img.shields.io/badge/native-SwiftUI%20%2B%20AppKit-1d1d1f?style=flat-square" alt="Native SwiftUI and AppKit">
  </p>
  <p>
    <a href="https://shelf-website-ecru.vercel.app/"><strong>Website</strong></a> ·
    <a href="https://github.com/knxxy205/Shelf/releases/download/v0.1.6/Shelf-0.1.6-universal.dmg"><strong>Download for Mac</strong></a> ·
    <a href="https://github.com/knxxy205/Shelf/releases/tag/v0.1.6">Release notes</a> ·
    <a href="https://github.com/knxxy205/Shelf/issues">Report an issue</a>
  </p>
  <p><sub>v0.1.6 Developer Preview · Universal DMG · macOS Sonoma 14+</sub></p>
</div>

<p align="center">
  <a href="https://shelf-website-ecru.vercel.app/#how-it-works"><img src="assets/readme/shelf-cover.png" width="960" alt="Shelf: a temporary home for your files"></a>
</p>

## What's new in 0.1.6

- **Browser shake:** summon Shelf while holding a compatible browser link or photo drag. Safari's WebKit URL/title format is supported alongside standard URL and raster formats.
- **Pinterest photo fallback:** Shelf tries the best available public photo first, including supported metadata beyond the page head. If that fails and the same dropped item contains an image, Shelf can use that image. No upscaling or browser login is used.
- **Import feedback:** see whether Shelf is finding, downloading, validating, or using the dropped image. Failed imports explain the available reason and what to try next.
- **Clearer previews:** the front card shows the whole photo. Rear photo cards share its layout and crop their photo to fill the preview area. Visible photo rows in Shelf Items also get thumbnails.
- **System appearance:** follow macOS, or choose Light or Dark. Existing explicit choices are preserved.
- **Menu bar controls:** a compact On/Paused switch makes Shelf's state easier to see. Pause preserves your staged items and preferences.

Read the installed version's notes in **Settings → About → What's New in 0.1.6**. Each GitHub release has its own version notes.

## Keep the drag going

Start dragging files in Finder, shake the pointer left and right, and drop onto Shelf. Switch to the destination, then drag out one item or the whole stack. Compatible browser links and images can also be staged. Shelf is a native macOS menu bar utility and works without an account.

Open it from **menu bar → Open Shelf** or **⌥ S** if you prefer. Shake is optional and can be enabled in setup or Settings.

| Feature | What it does |
| --- | --- |
| Shake to open | Summon during Finder and compatible browser drags, with adjustable sensitivity. |
| Three Finger Drag | Finder trackpad dragging without holding a physical mouse button; confirmed on the tested Intel Mac. |
| One item or the stack | Drag the center deck for all items; use the footer for the selected front item. |
| Files, links, and photos | Stage local references, HTTP(S) links, and supported browser images. No cloud upload. |
| Pinterest photo imports | Try the best available public source, then a supplied variant or same-item dropped image when available. |
| Appearance | System, Light, and Dark, with live changes. |
| Your setup | Configure the shortcut, thumbnails, auto-hide, menu bar, and optional Launch at Login. |
| Sparkle updates | Check manually or opt into automatic checks; choose when to install. |

## Install

1. [Download the Universal DMG](https://github.com/knxxy205/Shelf/releases/download/v0.1.6/Shelf-0.1.6-universal.dmg).
2. Quit an older running copy after finishing your staged items, open the DMG, and drag **Shelf.app** into **Applications**.
3. Open Shelf and complete the one-time setup. Shake and Launch at Login are optional.

**Developer Preview:** the app is ad hoc signed and has not been notarized by Apple. Gatekeeper may block first launch. Use the official release and follow [Apple's guidance](https://support.apple.com/en-us/102445) if needed.

## Update an existing installation

**Already using production v0.1.5?** Open **Check for Updates…** in the menu bar or **Settings → General → Updates**. The native Sparkle dialog offers the new version; choose to download, install, and relaunch.

Finish or remove staged items before the restart. Shelf postpones restart while entries, Undo, imports, outgoing drags, or other file work still need attention. Staging is session-only, so updates do not restore a populated deck after quitting. Preferences remain saved.

Enable **Automatically check for updates** in Settings if desired. Checks are optional and installation remains your choice. The updater verifies the ZIP with Ed25519 using the same public key as v0.1.5. This signature is separate from Apple notarization.

**QA builds:** apps named Shelf Release QA or Shelf Preview QA have a separate identity and their updater is disabled. Install the production **Shelf.app** to use the public update feed. Installations predating Sparkle need the DMG once.

## Everyday controls

| Action | How |
| --- | --- |
| Open | Menu bar, ⌥ S, or an enabled compatible shake |
| Stage | Drop files, folders, supported links, or photos |
| Export all | Drag the center stack |
| Export one | Select through Shelf Items, then drag the footer |
| Hide | Click ×; staged references stay for this session |
| Remove | Trash removes references with a short Undo |
| Clear | Clear All removes references and closes the panel |
| Read version notes | Settings → About → What's New |

Local originals offer Move; browser images, links, and mixed stacks offer Copy. The destination handles delivery. Cards leave Shelf only after AppKit reports an accepted operation. Cancellation or rejection keeps them.

**Clear and Remove never delete your original files.** Quitting ends the staging session; settings persist.

For Three Finger Drag, enable it in **System Settings → Accessibility → Pointer Control → Trackpad Options**, then enable Shake in Shelf. Shake while the Finder drag remains active.

## Compatibility and validation

| Item | Status |
| --- | --- |
| Minimum OS | macOS 14 Sonoma |
| Binary | Universal: x86_64 and arm64 |
| Build and native checks | Intel macOS 15.7.5, Swift 6.1.2, SDK 15.5 |
| Automated checks | 9 core checks and 21 native check groups |
| Signing | Ad hoc; not notarized |
| Apple Silicon | Both slices packaged; this version's runtime and updater still need testing |
| Updater runtime | Prior isolated A → B succeeded on Intel; final 0.1.5 → 0.1.6 is available for user testing |

Browser shake requires a usable drag representation. Safari and Chromium-family live gesture/drop observations exist; they do not establish support for every browser, site, or image. Some Pinterest pins expose no usable public photo. Directly dragging the image can help if the browser supplies its bytes. Imported photos are limited to 20 MiB and 40 megapixels; no browser cookies, credentials, or page scripts are used.

Delivery to Paseo Workspace and AI CMD remains unverified. Native fixture checks do not replace physical drag tests across applications.

## Verify downloads

The release includes [SHA256SUMS.txt](https://github.com/knxxy205/Shelf/releases/download/v0.1.6/SHA256SUMS.txt). Run `shasum -a 256` on the downloaded DMG or ZIP and compare the matching filename with that file. Sparkle independently validates the signed update archive before installation.

For the 0.1.6 Universal DMG:

```bash
shasum -a 256 Shelf-0.1.6-universal.dmg
```

Expected SHA-256:

```text
93cbdfaaa3fee03c2022715102cc818f71d332e4f114915f87d63889937920e5
```

See [CHANGELOG.md](CHANGELOG.md) for the feature history and each [GitHub release](https://github.com/knxxy205/Shelf/releases) for its installation notes.

## Build from source

Use a Mac with Swift 6 and a compatible macOS SDK through Xcode or Command Line Tools.

```bash
git clone https://github.com/knxxy205/Shelf.git
cd Shelf
scripts/build-app.sh release
swift run -c release ShelfCoreChecks
swift run -c release ShelfNativeChecks
scripts/build-dmg.sh
```

Open the app path printed by the script. Default source builds are ad hoc signed, have no production update configuration, and are not notarized. `build-dmg.sh` writes a Universal installer into `dist/`. Scripts refuse to overwrite existing app bundles or DMGs. Production feed/key configuration is supplied at build time; private signing keys never belong in the repository.

## Feedback

[Open an issue](https://github.com/knxxy205/Shelf/issues/new) with your macOS version, Mac architecture, Shelf version, browser or destination, and reproduction steps. For shake issues, mention mouse, pressed trackpad drag, or Three Finger Drag. Use disposable files and omit private paths or document contents.

---

<p align="center">Built for the space between picking a file up and putting it down.<br><a href="https://shelf-website-ecru.vercel.app/">Discover Shelf</a> · <a href="https://github.com/knxxy205/Shelf/releases">All releases</a></p>
