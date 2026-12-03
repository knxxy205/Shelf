<div align="center">
  <a href="https://shelf-website-ecru.vercel.app/">
    <img src="assets/shelf-app-icon.svg" width="112" height="112" alt="Shelf app icon">
  </a>

  <h1>Shelf</h1>
  <p><strong>Drag. Shake. Shelf.</strong></p>
  <p>A temporary home for your files, right when you need it.</p>

  <p>
    <a href="https://github.com/knxxy205/Shelf/releases/tag/v0.1.5"><img src="https://img.shields.io/badge/version-0.1.5-294d54?style=flat-square" alt="Version 0.1.5"></a>
    <img src="https://img.shields.io/badge/macOS-14%2B-1d1d1f?style=flat-square" alt="Requires macOS 14 or later">
    <img src="https://img.shields.io/badge/build-Universal-294d54?style=flat-square" alt="Universal build: Intel and Apple Silicon">
    <img src="https://img.shields.io/badge/native-SwiftUI%20%2B%20AppKit-1d1d1f?style=flat-square" alt="Native SwiftUI and AppKit">
  </p>

  <p>
    <a href="https://shelf-website-ecru.vercel.app/"><strong>Website</strong></a> ·
    <a href="https://github.com/knxxy205/Shelf/releases/download/v0.1.5/Shelf-0.1.5-universal.dmg"><strong>Download for Mac</strong></a> ·
    <a href="https://github.com/knxxy205/Shelf/releases/tag/v0.1.5">Release notes</a> ·
    <a href="https://github.com/knxxy205/Shelf/issues">Report an issue</a>
  </p>

  <p><sub>v0.1.5 Developer Preview · Universal DMG · macOS Sonoma 14+</sub></p>
</div>

<p align="center">
  <a href="https://shelf-website-ecru.vercel.app/#how-it-works">
    <img src="assets/readme/shelf-cover.png" width="960" alt="Shelf website cover: A temporary home for your files. Drop them here. Find their next home. Drag them there.">
  </a>
  <br>
  <sub>Explore the illustrated workflow on the <a href="https://shelf-website-ecru.vercel.app/#how-it-works">website</a>.</sub>
</p>

## Keep the drag going

Moving files between windows should not mean keeping the trackpad pressed while you find their destination. Shelf gives your files a place to wait.

Start a file drag in Finder, give the pointer a small left–right shake, and drop your files onto Shelf. Switch to the destination, then drag out one item or the whole stack. Shelf runs as a native menu bar utility and works without an account.

**Prefer a shortcut?** Open Shelf from the menu bar or press **⌥ S**. Shake is optional and can be enabled in setup or Settings.

## Highlights

| Feature | What it does |
| --- | --- |
| **Shake to open** | Summon Shelf while dragging files in Finder, with Low, Medium, or High sensitivity. |
| **Three Finger Drag** | Use macOS trackpad dragging and shake without holding a physical mouse button. Confirmed on the tested Intel Mac. |
| **One file or the whole stack** | Drag the center deck for all staged items, or use **Drag One Out** for the front item. |
| **Local files, links, and images** | Stage files and folders as references, plus browser links and raster images. No cloud upload. |
| **Pinterest photo import** | For public pins, fetches the largest recognized source available, with a bounded original-size attempt and source-size fallback. |
| **Sparkle updates** | Check manually or opt into automatic checks; installation waits while Shelf is busy. |
| **Light and Dark** | Choose either solid appearance in Settings. |
| **Your preferred setup** | Customize the global shortcut, previews, auto-hide, menu bar visibility, and optional Launch at Login. |

## Get started

1. **[Download the Universal DMG](https://github.com/knxxy205/Shelf/releases/download/v0.1.5/Shelf-0.1.5-universal.dmg).** Quit an older running copy of Shelf before updating.
2. Open the DMG and drag **Shelf.app** into **Applications**. Replace the previous copy if prompted.
3. Open Shelf from Applications and complete the one-time setup.
4. Enable **Shake to open** if you want to summon Shelf during a Finder drag. **Launch at Login** is optional and off by default.

> **Developer Preview:** this build is ad hoc signed and has not been notarized by Apple. macOS Gatekeeper may block first launch. Download from the official release and follow [Apple’s guidance for opening apps from an unidentified developer](https://support.apple.com/en-us/102445) if needed.

### Set up Three Finger Drag

In macOS, go to **System Settings → Accessibility → Pointer Control → Trackpad Options**. Enable trackpad dragging and select **Three Finger Drag**; the exact labels may vary by macOS version.

Then enable **Shake to open** in Shelf. Start dragging files in Finder with three fingers and move the pointer left and right while keeping the drag active. Dropping onto the panel stages the files. Three Finger Drag by itself does not summon Shelf.

## Everyday controls

| Action | How |
| --- | --- |
| Open Shelf | Menu bar → **Open Shelf**, **⌥ S** by default, or an enabled Finder shake. |
| Stage files | Drop local files or folders onto the panel. |
| Move everything | Drag the center stack to a destination that accepts Move. |
| Move one item | Use the list to choose the front item, then drag **Drag One Out**. |
| Hide the panel | Click **×**. Staged items stay available for the current session. |
| Remove an item | Use Trash. A short Undo is available. |
| Empty the shelf | **Clear All** removes staged references and closes the panel. |

**Your originals are not deleted when you clear or remove items from Shelf.** An accepted outbound drag can move them: the destination handles the transfer. If a drag is cancelled or rejected, the items remain on Shelf.

Staged items last for the current app session. Quitting clears the shelf; your preferences are saved.

## Update Shelf

The first installation requires the Universal DMG. Later versions can be installed through **Settings → Updates → Check for Updates**. Review the native update dialog and choose to install and relaunch. Shelf waits for active drags and imports to finish before restarting; it keeps staged references intact. Automatic checks can be enabled in Settings.

The updater verifies a signed archive with Ed25519 before installation. This is separate from Apple Developer ID signing and notarization: the current app is ad hoc signed and not notarized.

## Compatibility & preview status

| | Current status |
| --- | --- |
| Minimum system | macOS 14 Sonoma |
| Binary | Universal — `x86_64` and `arm64` |
| Intel runtime | Tested on macOS 15.7.5 |
| Apple Silicon runtime | Not yet documented as tested |
| Signing | Ad hoc; not notarized by Apple |
| File delivery | Local originals move; browser links/images and mixed stacks copy |

Shake testing is focused on Finder. Three Finger Drag has been confirmed on the tested Intel Mac; behavior across other devices and applications still needs validation. Menu bar and shortcut access are available as alternatives.

<details>
<summary><strong>Verify your download</strong></summary>

The v0.1.5 installer is **3,524,573 bytes**. In the directory containing your download, run:

```bash
shasum -a 256 Shelf-0.1.5-universal.dmg
```

Expected SHA-256:

```text
75331e52e92c1e87bccacc2b001c166802b5dddbed4bf3c5b60e44934561d2ee
```

</details>

## Build from source

Use a Mac with Swift 6 and a compatible macOS SDK installed through Xcode or Command Line Tools. The current build was validated with Swift 6.1.2 and SDK 15.5 on Intel macOS 15.7.5.

```bash
git clone https://github.com/knxxy205/Shelf.git
cd Shelf
scripts/build-app.sh release
```

Open the `Shelf.app` path printed by the script. Build outputs are ad hoc signed by default.

Run the checks:

```bash
swift run -c release ShelfCoreChecks
swift run -c release ShelfNativeChecks
```

Create a Universal installer:

```bash
scripts/build-dmg.sh
```

The installer is written to `dist/`. Build scripts refuse to overwrite an existing app bundle or DMG. Signing a local build does not notarize it.

## Feedback

Found a problem or have an idea? **[Open an issue](https://github.com/knxxy205/Shelf/issues/new)** with your macOS version, Mac architecture, Shelf version, and steps to reproduce it. For shake issues, mention whether you used a mouse, a pressed trackpad drag, or Three Finger Drag. Use dummy files in screenshots and omit private paths or document contents.

---

<p align="center">
  Built for the space between picking a file up and putting it down.<br>
  <a href="https://shelf-website-ecru.vercel.app/">Discover Shelf</a> ·
  <a href="https://github.com/knxxy205/Shelf/releases">All releases</a>
</p>
