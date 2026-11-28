# Screenshot Quick Markup

Fast macOS screenshot markup tool for `Option+Shift+S`.

Workflow:

1. Press `Option+Shift+S`
2. Drag an area, press `Space` to switch to window selection, or press `Return` for the full display under the pointer
3. Mark up or crop the image
4. Click `Copy & Close` (`Cmd+Return`), `Copy Text (OCR)` (`Cmd+Shift+T`), or use `Cmd+C` to copy without closing

You can also choose `Capture Window`, `Delayed Capture` (`3s` or `5s` for area/window), or `Mark Up Clipboard Image` from the menu bar item, and optionally toggle `Restore Open Sessions on Launch`.

Choose `Open Image…` (`Cmd+O`) or drop a local image onto the canvas to open it
in a new editor. The editor has a tool rail, a contextual inspector, and a
zoom/status bar, with native light and dark appearances.

## Build

```sh
cd /Users/yuhyeongchan/project/apps/screenshot-quick-markup
swift build -c release
```

## Run

```sh
MARKUP_BUILD_DIR="$(swift build -c release --show-bin-path)"
"$MARKUP_BUILD_DIR/screenshot-quick-markup"
```

## Editor Controls

- Tools: select, crop, pen, highlighter, arrow, rectangle, ellipse, blur/mosaic, opaque redaction, numbered marker, check, text
- Crop (`C`): drag handles or draw a new frame, press `Return` or click `Apply Crop` to apply nondestructively, or `Reset Crop` to restore the full image (supports undo/redo)
- Select supports click-to-select, drag-to-move, arrow-key nudging (`Shift` for 10pt), `Cmd+D` to duplicate, and `Delete`
- Hold `Shift` while drawing or resizing rectangles/ellipses for squares/circles, or arrows for 45° angle snapping
- Change a selected annotation's color, stroke width, text size, or text background pill in the inspector (slider drags coalesce into one undo step)
- Drag selection handles to resize shapes, blur areas, and redactions
- Double-click existing text, or choose `Edit Text`, to edit it; `Escape` cancels
- Editing, resizing, cropping, duplicating, and text changes support undo/redo
- Color swatches and custom color picker are available in the inspector
- Double-click the image to add text quickly
- Tool shortcuts (work under English and Korean/non-Latin IMEs): `V` select, `C` crop, `P` pen, `H` highlighter, `A` arrow, `R` rectangle, `O` ellipse, `B` blur, `X` redact, `N` marker, `K` check, `T` text
- Zoom controls: trackpad pinch-to-zoom, `Cmd++`/`=` zoom in, `Cmd+-` zoom out, `Cmd+0` actual size (`1:1`), `Cmd+9` fit to window
- `Cmd+Z`: undo
- `Cmd+Shift+Z`: redo
- `Cmd+C`: copy edited image to clipboard
- `Cmd+Shift+T`: copy recognized on-device text (OCR) to clipboard (respecting redactions/blurs)
- `Cmd+S`: save edited PNG
- `Cmd+Return`: copy edited image and close the window
- `Cmd+W`: close the current capture tab/window without changing the clipboard
- Toolbar `Undo`, `Redo`, `OCR`, `Delete`, `Copy`, `Save`, and `Copy & Close` buttons are available
- Closing the window normally discards the editor session without replacing the clipboard
- PNG export preserves the captured/cropped image's native pixel dimensions
- PNG encoding runs off the main thread. Editing pauses during export; unchanged exports are reused
- Redact paints opaque black over the final image, above other annotations; use it instead of blur for complete coverage

## Test

```sh
swift test
```

Tests cover core geometry, rendering, cropping, editing/undo, native text commands,
on-device OCR, session persistence, layout ambiguity, image import, redaction, and cache limits. See [PERFORMANCE.md](PERFORMANCE.md)
for scoped measurements and [IMPROVEMENT_PLAN.md](IMPROVEMENT_PLAN.md) for the
delivery scope and follow-up work.

## Source Layout

- `main.swift` handles process startup; `ScreenshotQuickMarkupApp` owns the app lifecycle and delayed/window capture orchestration.
- `ScreenCapture` and `CaptureOverlay` handle ScreenCaptureKit display/window capture and area/window selection.
- Editor window/view controllers manage window actions, shortcuts, OCR, and toolbar/inspector controls.
- `MarkupCanvasView` owns editing interactions, crop coordinate remapping, and history; `AnnotationRenderer` owns drawing, cropped/OCR rendering, PNG export, and the mosaic cache.
- `TextRecognizer` and `SessionStore` handle Vision text recognition and opt-in session storage.
- `Annotation`, `MarkupTool`, and `EditorPreferences` hold annotation data, tool metadata, and persisted settings.
- `ScreenshotQuickMarkupCore` contains UI-independent geometry.

## Install As Login Agent

```sh
cd /Users/yuhyeongchan/project/apps/screenshot-quick-markup
./install-launch-agent.sh
```

By default the bundle is ad-hoc signed, so macOS can ask for Screen Recording
permission again after the executable changes. If you have a stable local code
signing identity, preserve permission across rebuilds with:

```sh
SCREENSHOT_QUICK_MARKUP_SIGNING_IDENTITY="Apple Development: Your Name" ./install-launch-agent.sh
```

Logs:

- `/tmp/screenshot-quick-markup.out.log`
- `/tmp/screenshot-quick-markup.err.log`

## Screen Recording Permission

The installer builds a stable app bundle at:

```text
/Applications/Screenshot Quick Markup.app
```

Grant Screen Recording permission to `Screenshot Quick Markup.app`, not the raw
`.build/release/screenshot-quick-markup` executable. If macOS keeps returning
only the desktop wallpaper, remove the old raw executable entry from Screen
Recording, add the app bundle, then restart the launch agent.
