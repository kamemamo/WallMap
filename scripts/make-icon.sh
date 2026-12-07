#!/bin/bash
# アプリのアイコン Resources/AppIcon.icns を作り直す。使い方: scripts/make-icon.sh
set -euo pipefail
cd "$(dirname "$0")/.."

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
SET="$WORK/AppIcon.iconset"
mkdir -p "$SET" Resources

swiftc -O scripts/make-icon.swift -o "$WORK/make-icon"
for pt in 16 32 128 256 512; do
    "$WORK/make-icon" "$SET/icon_${pt}x${pt}.png" "$pt"
    "$WORK/make-icon" "$SET/icon_${pt}x${pt}@2x.png" "$((pt * 2))"
done
iconutil -c icns "$SET" -o Resources/AppIcon.icns
echo "作成しました: Resources/AppIcon.icns"
