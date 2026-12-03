# Changelog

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
