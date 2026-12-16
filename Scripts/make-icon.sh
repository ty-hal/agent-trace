#!/bin/bash
# Generate Assets/AppIcon.icns from the Graphite AI Quota artwork.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT_DIR="$ROOT/Assets"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
SOURCE="$OUT_DIR/Graphite/Usage/08-ai-quota.png"

ICONSET="$WORK/AppIcon.iconset"
mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
    sips -z "$s" "$s"       "$SOURCE" --out "$ICONSET/icon_${s}x${s}.png"   >/dev/null
    d=$((s * 2))
    sips -z "$d" "$d"       "$SOURCE" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done

iconutil -c icns "$ICONSET" -o "$OUT_DIR/AppIcon.icns"
echo "Wrote $OUT_DIR/AppIcon.icns"
