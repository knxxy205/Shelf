# Shelf for macOS

A temporary place for files while you find where they need to go.

**[Download Shelf for Mac (.dmg)](https://github.com/knxxy205/Shelf/releases/download/v0.1.0/Shelf-0.1.0-universal-local.dmg)** · [Release notes](https://github.com/knxxy205/Shelf/releases/tag/v0.1.0)

macOS 14 Sonoma or later · Intel & Apple Silicon · v0.1.0 Developer Preview

## How it works

1. **Open Shelf** from the menu bar or press **⌥ S**.
2. **Drop files or folders** onto the panel. Shelf holds their references while you switch windows or find the destination folder.
3. **Drag them out.** Grab the center deck to move every staged item, or drag **Move One** to move the front item only. Shelf removes items from the deck once the destination accepts the move.

| Control | What it does |
| --- | --- |
| Browse | View the staged files and choose which one sits at the front. |
| × | Hide the panel and keep the staged items for later in the same session. |
| Trash | Remove an item from the deck, with five seconds to undo. |
| Clear All | Empty the deck and close the panel. |

Trash and Clear All only remove references from Shelf. Your original files stay where they are.

## Install

1. [Download the Universal DMG](https://github.com/knxxy205/Shelf/releases/download/v0.1.0/Shelf-0.1.0-universal-local.dmg) and open it.
2. Drag **Shelf.app** into **Applications**.
3. Open **Shelf** from Applications and follow the one-time setup.

The preview is ad hoc signed and has yet to be notarized by Apple, so macOS Gatekeeper may block it on first launch. The app has been tested on Intel. Apple Silicon runtime testing is pending.

## Make it yours

Open **Settings** from the panel or menu bar to switch between Light and Dark, change the global shortcut, or configure file previews and auto-hide. You can also try the experimental shake gesture while dragging files in Finder.

In the current source build, enable **Settings → General → Launch at Login** to start Shelf in the menu bar when you sign in to your Mac. It starts off by default. If macOS asks for approval, use **Open Login Items** in Shelf. This feature is not included in the existing v0.1.0 download.

## Build from source

On a Mac with Swift 6 and the macOS SDK installed through Xcode or Command Line Tools, run from the repository root:

```bash
scripts/build-app.sh release
swift run -c release ShelfCoreChecks
swift run -c release ShelfNativeChecks
```

Open the `Shelf.app` path printed by the build script. For an Intel and Apple Silicon disk image, use `scripts/build-dmg.sh`. By default, build outputs are ad hoc signed for local testing.
