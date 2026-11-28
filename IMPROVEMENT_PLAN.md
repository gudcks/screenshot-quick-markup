# Editor improvement plan

## Current delivery — implemented

- Native light/dark editor: compact action header, vertical tool rail, contextual inspector, zoom/status footer.
- Re-edit annotation colors/widths, text background pills, and existing text; resize shapes, blur, and redaction using handles; duplicate selections (`Cmd+D`). Preserve undo/redo with single-step coalescing on continuous slider drags.
- Nondestructive crop (`C`) with 3×3 guide, handle resizing, undo/redo, reset, and coordinate remapping for previews and exports.
- ScreenCaptureKit capture engine with area capture, interactive window capture (`Space` toggle or menu bar), multi-display Quartz-to-AppKit coordinate mapping, and 3s/5s delayed capture with floating countdown HUD.
- On-device Vision text recognition (`Cmd+Shift+T` or header OCR button), preserving redactions and mosaic masks while hiding regular annotations from OCR.
- Opt-in session restoration (`Restore Open Sessions on Launch` in menu bar) saving PNG backing + JSON annotations/crop metadata with `0700` directory permissions.
- Ergonomic canvas refinements: Shift-constrained squares/circles and 45° arrows, edge-clamped drags, trackpad pinch-to-zoom and `Cmd+=/−/0/9` zoom shortcuts, `Cmd+Return` Copy & Close, smart text field sizing, clean arrow shafts, sRGB color matching, and ANSI key-code fallback for Korean/non-Latin IMEs.
- Opaque redaction, drawn last in previews and exports so overlapping blur cannot reveal the original image.
- Open local image files and drag images into the editor.
- Invalidate changed regions and skip off-region annotations using cached screen-space bounds.
- Bounded mosaic LRU cache; measure cache churn and draw costs before/after.
- Responsive PNG export: retain AppKit drawing on the main actor, encode an immutable image off the main actor, reuse unchanged export results across sync and async paths.

## Validation

- Existing geometry and rendering regressions; editing, crop, redaction, OCR, session store, cache, keyboard routing, and input tests.
- Compare legacy annotation output; opaque redaction must survive overlapping annotations and OCR extraction.
- Inspect `900×620` and `1200×780` editor layouts in light and dark appearances across active tools (`EditorLayoutTests`).
- Record benchmark fixture, hardware/runtime, sample counts and timing boundary; do not claim end-to-end frame rates from offscreen drawing measurements.
- Keep capture permissions and app deployment separate from code validation.

Current results: 65 automated tests across 10 suites (`46` in `ScreenshotQuickMarkupTests`, `19` in `ScreenshotQuickMarkupCoreTests`), 15 byte-identical legacy PNG exports, and light/dark layout validation across `900×620` and `1200×780` with no ambiguity. Local drawing measurements and their limits are recorded in [PERFORMANCE.md](PERFORMANCE.md).

## Subsequent deliveries

- Change-command history only if memory profiles justify replacing array snapshots.
