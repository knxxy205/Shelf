# Changelog

## 0.1.7 — build 21

- Offer Copy as well as Move for local-only drags so copy-only destinations can accept files. Browser photos expose a local file representation as well as a Finder file promise.
- Pin cards for repeated use; drag individual rows directly from the compact Shelf Items list. Right-click and row actions share menu symbols.
- Copy full-resolution image pixels as PNG or save the exact imported file. Render first-page PDF previews.
- Prefer higher-resolution browser photo sources when available. Compare validated pixel dimensions and retain a fallback from the same drop if needed. Show actual imported dimensions without upscaling.
- Reuse deck thumbnails in the list, defer menu controls until needed, and include a new themed Universal installer.

Requires macOS 14 or later. Built for Intel and Apple Silicon; native checks and launch were verified on Intel. Site and drop-target compatibility vary. The installer is ad hoc signed and not notarized.

## 0.1.6 — build 16

- Summon Shelf during compatible browser link and image drags, including Safari's WebKit URL/title representation.
- Preserve a bounded image fallback from the same Pinterest drop. Prefer an available public original or supplied variant, then use the browser's dropped image if available.
- Resolve supported public Pinterest metadata beyond the HTML head within a bounded response prefix.
- Show import progress and useful failure reasons without using browser credentials or exposing dropped URLs in diagnostics.
- Fit the entire front photo; reuse its card layout with cropped rear photo previews. Add thumbnails for visible photo rows in Shelf Items.
- Follow macOS with System appearance by default for new installations; preserve existing explicit Light/Dark choices.
- Use a compact native On/Paused menu bar control and show installed-version notes in Settings → About.

### Validation and known limits

Universal for Intel and Apple Silicon, macOS 14+. Native checks cover browser admission, raster fallback, cancellation, thumbnail limits, ordering, Undo, and updater readiness. The current version's Apple Silicon runtime, final production 0.1.5 → 0.1.6 update, and delivery to Paseo Workspace/AI CMD remain to be tested. Public Pinterest photos and browser drag formats vary; not every pin can be imported. App bundles are ad hoc signed and not notarized.

## 0.1.5 — build 7

- Added Sparkle updates with signed Ed25519 archives and optional automatic checks.
- Added bounded public Pinterest photo lookup with original and supplied-image candidates.
- Updated the teal app icon, Welcome, and About presentation.
- Published Universal DMG, ZIP, and appcast. An isolated Sparkle A → B update was verified on Intel.
