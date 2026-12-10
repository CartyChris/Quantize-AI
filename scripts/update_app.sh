#!/bin/zsh
# Updates the copy of Quantize AI in Applications to the one in dist, keeping a backup of the old one.
# Local additions to its engine folder (such as a launcher wrapped around llama-server) are carried over.
set -euo pipefail
cd "$(dirname "$0")/.."
NEW="${NEW:-$PWD/dist/Quantize AI.app}"; DST="${DST:-/Applications/Quantize AI.app}"
STAGE="${DST:h}/.Quantize AI.update.app"; KEEP="$HOME/Library/Application Support/Quantize AI Backups"
ver() { /usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$1/Contents/Info.plist" }
codesign --verify --deep "$NEW"
rm -rf "$STAGE"; ditto "$NEW" "$STAGE"
if [[ -d "$DST" ]]; then
  OB="$DST/Contents/Resources/bin"; NB="$STAGE/Contents/Resources/bin"
  if [[ -f "$OB/llama-server-original" ]] && ! file "$OB/llama-server" | grep -q Mach-O; then
    mv "$NB/llama-server" "$NB/llama-server-original"; cp -p "$OB/llama-server" "$NB/llama-server"
  fi
  for f in "$OB"/*(N); do [[ -e "$NB/${f:t}" ]] || cp -Rp "$f" "$NB/"; done
  for f in "$NB"/*; do codesign --force -s - "$f" 2>/dev/null || true; done
  codesign --force --deep -s - "$STAGE" 2>/dev/null
fi
codesign --verify --deep "$STAGE"
if [[ -d "$DST" ]]; then
  mkdir -p "$KEEP"; ditto -c -k --keepParent "$DST" "$KEEP/Quantize AI $(ver "$DST") $(date +%Y%m%d-%H%M%S).zip"
  OLD="${DST:h}/.Quantize AI.old.app"; rm -rf "$OLD"; mv "$DST" "$OLD"
  mv "$STAGE" "$DST" || { mv "$OLD" "$DST"; exit 1 }
  rm -rf "$OLD"
else mv "$STAGE" "$DST"; fi
echo "Quantize AI is now $(ver "$DST"). If it was open, quit and reopen it."
