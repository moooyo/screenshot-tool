# WeSnap

A lightweight, native macOS SwiftUI + AppKit screenshot tool powered by offline CoreML models converted from WeChat's `XNET v26` vision models—zero WeChat login, zero `libwxocr.dylib`, ~19 MB total compiled models running on Apple Silicon.

## Features

- **Smart Capture & Window Snapping** (`⌘⇧A`): `ScreenCaptureKit` Retina display capture, hover-to-snap window highlighting, freeform selection, and a live 120Hz pixel magnifier loupe.
- **Annotations & Redaction**: Rectangle, ellipse, tapered arrow, freehand pen, translucent highlighter, inline text, numbered callout badges, and manual mosaic / Gaussian blur / solid-color masks with undo/redo (`⌘Z` / `⌘⇧Z`).
- **Auto Privacy Redaction (`PrivacyDetectV8`)**: One-click detection of chat avatars, group titles, nicknames, and sensitive text lines; click any dashed bounding box to toggle individual masks and switch between Mosaic, Blur, and Solid styles.
- **Offline Chinese/English OCR (`text_det` + `text_rec_zh13562` + `paragraph_det`)**: Interactive line selection overlay with paragraph layout reconstruction and one-click copy.
- **Desktop Pin (`P`)**: Frameless always-on-top floating windows across Spaces with drag, scroll-wheel zoom, `⌥`+scroll opacity, and right-click Copy / Save / Auto Privacy / OCR / QR scan.
- **QBar QR & Barcode Scanner (`QBarDet` + `QBarSeg` + `DeepSR 2x`)**: Localizes small or distant QR codes, applies 2x super-resolution when needed, and decodes via Apple Vision.
- **Scrolling Long Screenshot**: Fixed-header/footer-aware normalized cross-correlation stitching (`Accelerate/vDSP`) with a floating live preview panel.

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
- `Sources/WeSnapCore/` — CoreML inference engines (`PrivacyDetector`, `OCREngine`, `QBarEngine`), `LongScreenshotStitcher`, `AnnotationRenderer`, `ScreenCaptureService`, and `GlobalHotKeyManager`.
- `Sources/WeSnap/` — Native SwiftUI + AppKit menu bar app, fullscreen capture overlay, pin windows, long screenshot controller, and preferences.
- `Tests/WeSnapCoreTests/` — End-to-end Swift Testing suite.
