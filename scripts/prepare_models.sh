#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
WECHAT_RES="${1:-/Applications/WeChat.app/Contents/Resources}"
OUT_DIR="${2:-$REPO_ROOT/Resources/Models}"
PYTHON_BIN="${PYTHON_BIN:-python3}"

if [[ ! -d "$WECHAT_RES" ]]; then
  echo "Error: WeChat Resources directory not found at $WECHAT_RES" >&2
  exit 1
fi

TMP_PKG="$(mktemp -d)"
trap 'rm -rf "$TMP_PKG"' EXIT

mkdir -p "$OUT_DIR"

MODELS=(
  "PrivacyDetectV8.0.26.xnet"
  "text_det_fp16_v2.xnet"
  "text_rec_zh13562_fp16_v2.xnet"
  "paragraph_det_fp16_v2.xnet"
  "QBarDetV1.7.0.26.xnet"
  "QBarSegV1.1.0.26.xnet"
  "DeepSR_REPSR_R_M4C16_Flip_ep24.xnet"
)

XNET_ARGS=()
for m in "${MODELS[@]}"; do
  src="$WECHAT_RES/$m"
  if [[ ! -f "$src" ]]; then
    echo "Error: Missing model $src" >&2
    exit 1
  fi
  XNET_ARGS+=("$src")
done

echo "[1/3] Converting ${#MODELS[@]} WeChat XNET v26 models to CoreML (.mlpackage)..."
"$PYTHON_BIN" "$SCRIPT_DIR/xnet2coreml.py" "$TMP_PKG" "${XNET_ARGS[@]}"

echo "[2/3] Compiling .mlpackage -> .mlmodelc with Xcode coremlcompiler..."
for pkg in "$TMP_PKG"/*.mlpackage; do
  name="$(basename "$pkg" .mlpackage)"
  rm -rf "$OUT_DIR/$name.mlmodelc"
  xcrun coremlcompiler compile "$pkg" "$OUT_DIR" >/dev/null
  echo "  compiled $name.mlmodelc"
done

echo "[3/3] Copying OCR charset..."
cp "$WECHAT_RES/charset_zh13562.txt" "$OUT_DIR/charset_zh13562.txt"

echo "Done! Models ready in $OUT_DIR:"
du -sh "$OUT_DIR"/*.mlmodelc "$OUT_DIR/charset_zh13562.txt"
