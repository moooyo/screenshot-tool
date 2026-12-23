# WeSnap

A lightweight, native macOS SwiftUI + AppKit screenshot tool powered by offline CoreML models converted from WeChat's `XNET v26` vision models—zero WeChat login, zero `libwxocr.dylib`, ~19 MB total compiled models running on Apple Silicon.

## Features

- **Smart Capture & Window Snapping** (`⇧⌘A`): `ScreenCaptureKit` Retina display capture, spring-animated window snapping with transparent rounded window corners, whole-edge resizing, circular 132pt sRGB pixel magnifier (`C` to copy `#RRGGBB`), and bottom Capture / Scrolling Capture mode bar (`⇥`).
- **Annotations & Redaction**: Shape (`1`: Rectangle / Ellipse), Arrow (`2`), Pen (`3`), Multiply Highlighter (`4`), Outlined Inline Text (`5`), Numbered Callouts (`6`), and Redact (`7`: Mosaic / Blur / Solid brush or `⇧`-drag rectangle) with per-tool remembered styles, selection & drag-to-move, `⌫` delete, and snapshot undo/redo (`⌘Z` / `⇧⌘Z`).
- **Auto-Redact (`PrivacyDetectV8`)**: Selecting the Redact tool (`7`) automatically detects and masks the categories configured in Settings (Avatars, Nicknames, Faces, IDs & Codes, Body Text), supports `⌘Z` undo and live Mosaic / Blur / Solid switching, plus manual brush / `⇧`-rectangle redaction and click-to-toggle individual boxes.
- **Combined Offline Recognition (`O`)**: Runs Chinese/English OCR (`text_det` + `text_rec_zh13562` + `paragraph_det`) and QR/Barcode scanning (`QBarDet` + `QBarSeg` + `DeepSR 2x`) in parallel with drag-to-select lines, one-click redaction, By Paragraph / By Line side panel, and floating QR action capsules.
- **Scrolling Capture** (`⇧⌘L` or `L`): Click-through scrim & corner brackets, floating control bar with Auto-Scroll (`Space`), Undo Last Section (`⌘Z`), and downsampled live preview with direct drag-to-trim handles.
- **Desktop Pin (`P`)**: Frameless always-on-top floating windows with external floating hover bar, scroll-wheel zoom, `⌥`+scroll opacity, combined OCR & QR recognition (`O`), Auto-Redact (`M`), click-through mode, and native context menu.
- **Menu Bar & Capture History**: Quick-copy recent thumbnails in the status menu, green checkmark completion feedback, and a day-grouped justified Capture History window with inline preview and keyboard shortcuts (`⌘C`, `P`, `O`, `⌘S`, `⌫`, `Space`).
- **Settings & Onboarding**: Native toolbar Preferences window (General, Shortcuts, Recognition, Permissions) and first-launch Screen Recording onboarding.

## Shortcuts

### Global
- `⇧⌘A` — Capture
- `⇧⌘L` — Scrolling Capture

### While Capturing
- `1` … `7` — Shape, Arrow, Pen, Highlighter, Text, Number, Redact
- `O` / `L` / `P` — Recognize / Scrolling Capture / Pin
- `C` — Copy Color Value (while selecting)
- `⇥` — Switch Capture / Scrolling Capture (while selecting)
- `⌫` — Delete selected annotation
- `⌘A` / `⌘C` — Select All / Copy (Text in Recognize, Image & Finish in Markup)
- `⌘S` / `⌘Z` / `⇧⌘Z` / `↩` / `Esc` — Save / Undo / Redo / Copy & Finish / Back or Cancel

## Quick Start

### 1. Convert & Compile Offline CoreML Models (One-Time)

Requires Python 3.12 with `coremltools` and `numpy` installed, plus local `/Applications/WeChat.app` (v4.x):

```bash
PYTHON_BIN=/path/to/python3.12 make models
```

This parses the 7 `XNET v26` models directly via CoreML MIL Builder (`scripts/xnet_parser.py` & `scripts/xnet2coreml.py`), compiles them with `xcrun coremlcompiler` into `Resources/Models/*.mlmodelc`, and copies `charset_zh13562.txt`.

### 2. Build, Test, and Bundle `WeSnap.app`

```bash
make test
make app
open dist/WeSnap.app
```

## Project Layout

- `scripts/xnet_parser.py` — Standalone XNET v26 binary model parser.
- `scripts/xnet2coreml.py` — Direct XNET v26 → CoreML FP16 MIL converter.
- `Sources/WeSnapCore/` — CoreML inference engines (`PrivacyDetector`, `OCREngine`, `QBarEngine`), `LongScreenshotStitcher`, `AnnotationRenderer`, `ScreenCaptureService`, `GlobalHotKeyManager`, and pure UI layout helpers.
- `Sources/WeSnap/` — Theme & Liquid Glass controls (`Theme/`), Capture Overlay, Scrolling Capture, Desktop Pins, Capture History, Preferences, and Welcome onboarding.
- `Tests/WeSnapCoreTests/` — End-to-end Swift Testing suite.
