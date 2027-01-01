#!/bin/zsh
# Builds "Quantize AI.app" (release) and, with --dmg, a distributable disk image.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
VERSION="1.7.0"
OUT="${OUT:-$ROOT/dist}"                       # OUT=… builds elsewhere, so a running copy in dist is left alone
BUNDLE_ID="${BUNDLE_ID:-ai.quantize.app}"      # a different id keeps test settings apart from yours
APP="$OUT/Quantize AI.app"

echo "▸ Compiling shaders…"
xcrun metal -std=metal3.1 -mmacosx-version-min=14.0 -O2 -ffast-math Resources/Scenes.metal -o Resources/Scenes.metallib
if [[ "${THUMBS:-}" == 1 || ! -d Resources/scenes ]]; then
  swift build -c release --product qai 2>&1 | grep -E "error:" || true
  for m in "" --light; do QAI_RESOURCES="$ROOT/Resources" "$(swift build -c release --show-bin-path)/qai" scenes Resources/scenes --w 560 --h 350 --ext jpg --t 40 $m >/dev/null; done
fi

echo "▸ Compiling (release)…"
mkdir -p .build; LOG="$ROOT/.build/app-build.log"
swift build -c release --product QuantizeAI > "$LOG" 2>&1 || { grep -E "error" "$LOG" | head -20; echo "  the build failed; the whole log is in $LOG"; exit 1; }
tail -1 "$LOG"
BIN="$(swift build -c release --show-bin-path)/QuantizeAI"

echo "▸ Assembling bundle…"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/bin"
cp "$BIN" "$APP/Contents/MacOS/QuantizeAI"
cp Resources/qai_*.py Resources/calibration.txt Resources/Scenes.metallib Resources/coding_exam.json "$APP/Contents/Resources/"
cp -R Resources/nvidia "$APP/Contents/Resources/nvidia"
cp -R Resources/scenes "$APP/Contents/Resources/scenes"
find Resources -name __pycache__ -prune -exec rm -rf {} +
cp -R Resources/llama "$APP/Contents/Resources/llama"
cp Resources/bin/llama-* "$APP/Contents/Resources/bin/"
[ -f Resources/bin/uv ] && cp Resources/bin/uv "$APP/Contents/Resources/bin/uv"
[ -f Resources/ACKNOWLEDGEMENTS.md ] && cp Resources/ACKNOWLEDGEMENTS.md "$APP/Contents/Resources/"

if [ ! -f Resources/AppIcon.icns ]; then
  swift scripts/make_icon.swift "$ROOT/.build/AppIcon.iconset" >/dev/null
  iconutil -c icns "$ROOT/.build/AppIcon.iconset" -o Resources/AppIcon.icns
fi
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Quantize AI</string>
  <key>CFBundleDisplayName</key><string>Quantize AI</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleExecutable</key><string>QuantizeAI</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>13</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSHumanReadableCopyright</key><string>Quantize AI — built on llama.cpp and mlx-lm (MIT).</string>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key><string>GGUF Model</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>CFBundleTypeExtensions</key><array><string>gguf</string></array>
    </dict>
    <dict>
      <key>CFBundleTypeName</key><string>Model Folder</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>LSItemContentTypes</key><array><string>public.folder</string></array>
    </dict>
  </array>
</dict>
</plist>
PLIST

echo "▸ Signing (ad hoc)…"
for f in "$APP/Contents/Resources/bin/"*; do codesign --force -s - "$f" 2>/dev/null; done
codesign --force --deep -s - "$APP" 2>&1 | tail -1
codesign --verify --deep "$APP" && echo "  signature ok"
du -sh "$APP" | awk '{print "  bundle size: " $1}'

if [[ "${1:-}" == "--dmg" ]]; then
  echo "▸ Building DMG…"
  STAGE="$ROOT/.build/dmg-stage"
  DMG="$OUT/Quantize-AI-$VERSION.dmg"
  rm -rf "$STAGE" "$DMG"
  mkdir -p "$STAGE"
  cp -R "$APP" "$STAGE/"
  ln -s /Applications "$STAGE/Applications"
  hdiutil create -volname "Quantize AI" -srcfolder "$STAGE" -ov -format UDZO -imagekey zlib-level=9 "$DMG" | tail -1
  rm -rf "$STAGE"
  ls -lh "$DMG" | awk '{print "  " $9 " (" $5 ")"}'
fi
