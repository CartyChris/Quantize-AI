#!/bin/zsh
# The disk image itself: sound, signed, and holding everything 1.6.1 held.
set -euo pipefail
(cd new && shasum -a 256 -c SHA256SUMS.txt)
curl -fsSL -o old.dmg https://github.com/CartyChris/Quantize-AI/releases/download/v1.6.1/Quantize-AI-1.6.1.dmg
hdiutil verify -quiet new/*.dmg && echo "@@ image verifies"
mkdir mo mn; hdiutil attach -quiet -nobrowse -readonly -mountpoint $PWD/mo old.dmg; hdiutil attach -quiet -nobrowse -readonly -mountpoint $PWD/mn new/*.dmg
for m in mo mn; do (cd $m && find . -not -path './.*' | sort) > $m.txt; A="$PWD/$m/Quantize AI.app"
  echo "@@ $m $(defaults read "$A/Contents/Info.plist" CFBundleShortVersionString) min $(defaults read "$A/Contents/Info.plist" LSMinimumSystemVersion) files $(wc -l < $m.txt)"
  codesign --verify --deep --strict "$A" && echo "@@ $m signature ok"
  for f in "$A"/Contents/MacOS/* "$A"/Contents/Resources/bin/*; do echo "${f:t} $(lipo -archs "$f") $(otool -l "$f" | grep -A3 LC_BUILD_VERSION | grep -E 'minos|sdk' | tr -s '\n ' ' ') $(stat -f %z "$f") $(shasum -a 256 "$f" | cut -c1-64)"; done; done
echo "@@ files that changed name:"; diff mo.txt mn.txt | grep '^[<>]' | head -60 || true
echo "@@ resource files with different content:"; diff -rq "mo/Quantize AI.app/Contents/Resources" "mn/Quantize AI.app/Contents/Resources" | head -60 || true
for t in quantize server imatrix perplexity; do
  for m in mo mn; do { "$PWD/$m/Quantize AI.app/Contents/Resources/bin/llama-$t" --help 2>&1 || true; } | grep -oE -- '--[a-z][a-z0-9-]+' | sort -u > $m.$t; done
  echo "@@ llama-$t: options only in the old one: $(comm -23 mo.$t mn.$t | tr '\n' ' ')"; done
python3 - <<'P'
import re,subprocess
src=open('mn/Quantize AI.app/Contents/Resources/llama/gguf-py/gguf/constants.py').read()
names=set(re.findall(r'MODEL_ARCH\.\w+:\s*"([^"]+)"',src)); got={}
for m in('mo','mn'): got[m]=set(open(f'{m}/Quantize AI.app/Contents/Resources/bin/llama-quantize','rb').read().split(b'\0'))
b=lambda n,m:n.encode() in got[m]
print('@@ model families',len(names),'old engine knows',sum(b(n,'mo') for n in names),'new',sum(b(n,'mn') for n in names),'lost',sorted(n for n in names if b(n,'mo') and not b(n,'mn')))
P
python3 - <<'P'
import re,sys
src=open('mn/Quantize AI.app/Contents/Resources/llama/gguf-py/gguf/constants.py').read()
b=open('mn/Quantize AI.app/Contents/Resources/bin/llama-quantize','rb').read()
lost=[n for n in set(re.findall(r'MODEL_ARCH\.\w+:\s*"([^"]+)"',src)) if b'\0'+n.encode()+b'\0' not in b]
print('@@ families the converter knows and the engine does not:',lost); sys.exit(bool(lost))
P
"mn/Quantize AI.app/Contents/Resources/bin/llama-server" --version 2>&1 | head -2
grep -q "build 11541, commit ce8c04021" <("mn/Quantize AI.app/Contents/Resources/bin/llama-server" --version 2>&1) && echo "@@ engine version as before"
