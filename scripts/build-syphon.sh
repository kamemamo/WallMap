#!/bin/bash
# Frameworks/Syphon.xcframework を Syphon 公式のソースから作り直す。
# 使い方: scripts/build-syphon.sh [コミット]（省略すると下の固定のコミット）
set -euo pipefail
cd "$(dirname "$0")/.."

REV="${1:-f4761677a45b8034a3c2069ec0f3d2553da81fba}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

git clone -q https://github.com/Syphon/Syphon-Framework.git "$WORK/src"
git -C "$WORK/src" checkout -q "$REV"

xcodebuild archive -quiet \
    -project "$WORK/src/Syphon.xcodeproj" -scheme Syphon -configuration Release \
    -destination "generic/platform=macOS" -archivePath "$WORK/Syphon.xcarchive" \
    SKIP_INSTALL=NO BUILD_LIBRARY_FOR_DISTRIBUTION=YES CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO

rm -rf Frameworks/Syphon.xcframework
xcodebuild -create-xcframework \
    -framework "$WORK/Syphon.xcarchive/Products/Library/Frameworks/Syphon.framework" \
    -output Frameworks/Syphon.xcframework
cp "$WORK/src/License.txt" Frameworks/Syphon-License.txt
echo "作成しました: Frameworks/Syphon.xcframework（$REV）"
