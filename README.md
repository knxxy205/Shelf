# Shelf for macOS

<img src="assets/shelf-app-icon.svg" width="96" height="96" alt="Shelf's teal 3D app icon">

A temporary place for files while you find where they need to go.

The v0.1.3 source update introduces the teal 3D app icon, also used in Welcome and About. The latest published installer below is still v0.1.2.

**[Download Shelf for Mac (.dmg)](https://github.com/knxxy205/Shelf/releases/download/v0.1.2/Shelf-0.1.2-universal-local.dmg)** · [Release notes](https://github.com/knxxy205/Shelf/releases/tag/v0.1.2)

macOS 14 Sonoma or later · Intel & Apple Silicon · v0.1.2 Developer Preview

## How it works

1. **Open Shelf** from the menu bar or press **⌥ S**.
2. **Drop files or folders** onto the panel. Shelf holds their references while you switch windows or find the destination folder.
3. **Drag them out.** Grab the center stack to move every staged item, or drag **Drag One Out** to move the front item. Shelf removes items from the deck once the destination accepts the move.

| Control | What it does |
| --- | --- |
| List | View staged files and choose which one is in front. |
| × | Hide the panel and keep staged items for later in the same session. |
| Trash | Remove the front item from the shelf. |
| Clear All | Empty the shelf and close the panel. |
| Drag One Out | Move the front item only. |

Trash and Clear All only remove references from Shelf. Your original files stay where they are.

## Install

1. [Download the latest published Universal DMG (v0.1.2)](https://github.com/knxxy205/Shelf/releases/download/v0.1.2/Shelf-0.1.2-universal-local.dmg) and open it.
2. Drag **Shelf.app** into **Applications**.
3. Open **Shelf** from Applications and follow the one-time setup.

The preview is ad hoc signed and has yet to be notarized by Apple, so macOS Gatekeeper may block it on first launch. The updated Finder shake and drop were exercised on Intel. Apple Silicon runtime testing is pending.

## Make it yours

Open **Settings** from the panel or menu bar to switch between Light and Dark, change the global shortcut, or configure file previews and auto-hide. Turn on **Shake to open Shelf** to summon Shelf by moving a file in Finder left and right with a mouse or trackpad. Choose Low, Medium, or High sensitivity.

On first launch, choose whether to **Launch at Login** on the **Set up Shelf** screen. It starts off by default and can be changed later in **Settings → General**. If macOS asks for approval, use **Open Login Items** in Shelf.

## Build from source

On a Mac with Swift 6 and the macOS SDK installed through Xcode or Command Line Tools, run from the repository root:

```bash
scripts/build-app.sh release
swift run -c release ShelfCoreChecks
swift run -c release ShelfNativeChecks
```

Open the `Shelf.app` path printed by the build script. For an Intel and Apple Silicon disk image, use `scripts/build-dmg.sh`. By default, build outputs are ad hoc signed for local testing.
