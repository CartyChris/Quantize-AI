#!/bin/zsh
# Lab: build, time and photograph the app on a GitHub Mac. Not part of the product.
set -uo pipefail; setopt null_glob
cd "$(dirname "$0")/.."; R=$PWD; mkdir -p shots work models
say() { print -r -- "@@SAY $*"; }
t() { local n=$1; shift; local a=$(python3 -c 'import time;print(time.time())'); "$@"; local c=$?; say "$n $(python3 -c "import time;print(round(time.time()-$a,2))")s exit=$c"; return $c; }
curl -fsSL -o models/Smol-f16.gguf https://huggingface.co/bartowski/SmolLM2-135M-Instruct-GGUF/resolve/main/SmolLM2-135M-Instruct-f16.gguf
export LLAMA_ARG_DEVICE=none; L=Q8_0,Q5_K_M,Q4_K_M
if [ "$1" = cli ]; then
swift build -c release --product qai 2>&1 | grep -E "error:|Build of"; Q=$(swift build -c release --show-bin-path)/qai; [ -x $Q ] || exit 1; export QAI_RESOURCES=$R/Resources
$Q selftest | grep -v "^PASS"; $Q selftest | grep -c "^PASS"
export PATH=$HOME/venv/bin:$PATH
python -c "
from huggingface_hub import snapshot_download as s
s('Qwen/Qwen2.5-0.5B-Instruct', local_dir='models/qwen', allow_patterns=['*.json','*.safetensors','*.txt'])" 2>/dev/null; ls models/qwen | tr '\n' ' '
g() { grep -v "%\|log: \\$\|size  =" | cut -c1-230; }
t gguf-run $Q run models/Smol-f16.gguf --out work/g --steps $L --budget 16 2>&1 | g
t gguf-rerun $Q run models/Smol-f16.gguf --out work/g --steps $L --budget 16 2>&1 | tail -12
t gguf-run-b $Q run models/Smol-f16.gguf --out work/g2 --steps $L --budget 16 2>&1 | grep SAY
X=8bit,6bit,4bit
t mlx-qwen $Q run models/qwen --out work/m --format mlx --steps $X --budget 16 --no-probes 2>&1 | g | tail -12
t mlx-qwen-b $Q run models/qwen --out work/m2 --format mlx --steps $X --budget 16 --no-probes 2>&1 | grep SAY
if grep -q -- "--fresh" Sources/qai/main.swift; then
( $Q run models/Smol-f16.gguf --out work/k --steps $L --budget 16 > work/kill.log 2>&1 & p=$!; while ! grep -q "Q5_K_M. done" work/kill.log; do sleep 0.3; kill -0 $p || break; done; sleep 1; kill -9 $p )
say "killed after $(grep -c '. done' work/kill.log) steps"; ls -A work/k/*
t gguf-after-kill $Q run models/Smol-f16.gguf --out work/k --steps $L --budget 16 2>&1 | g
t gguf-fresh $Q run models/Smol-f16.gguf --out work/k --steps $L --budget 16 --fresh 2>&1 | grep -c kept
t gguf-thorough $Q run models/Smol-f16.gguf --out work/k --steps $L --budget 16 --chunks 16 --no-probes 2>&1 | grep "±\|SAY\|Quantizing"
( unset LLAMA_ARG_DEVICE; t gpu-run $Q run models/Smol-f16.gguf --out work/f --steps Q4_K_M --budget 16 --no-imatrix --no-probes 2>&1 | g )
# continue a fine-tune: 30 steps, killed after a checkpoint, then carried on
fi
cat work/g/*/REPORT.md; exit 0
fi
swift build -c release --product qai 2>&1 | tail -1; $HOME/venv/bin/python -V; export PATH=$HOME/venv/bin:$PATH
OUT=$R/dist BUNDLE_ID=ai.quantize.lab t build-app scripts/build_app.sh 2>&1 | grep -v "warning\|^ *|" | tail -12
cp -a Resources/bin/*.dylib "$R/dist/Quantize AI.app/Contents/Resources/bin/"
A="$R/dist/Quantize AI.app/Contents/MacOS/QuantizeAI"; [ -x "$A" ] || exit 1
shot() { local n=$1 after=$2; shift 2; ( "$A" --capture $R/shots/$n.png --after $after --pet off --scene none "$@" >/dev/null 2>&1 & p=$!; for i in {1..$((after+25))}; do kill -0 $p 2>/dev/null || break; sleep 1; done; kill -9 $p 2>/dev/null ); [ -f $R/shots/$n.png ] || say "no picture $n"; }
S=(--attach $R/models/Smol-f16.gguf --steps $L)
( "$A" --scene none $S --out $R/work/c --start >/dev/null 2>&1 & p=$!; for i in {1..150}; do [ -f work/c/Smol/Smol-Q5_K_M.gguf ] && break; sleep 1; done; sleep 2; kill -9 $p ); say "app killed; files: $(ls work/c/Smol | tr '\n' ' ')"; pkill llama
system_profiler SPDisplaysDataType | grep Resolution
B=$(/usr/libexec/PlistBuddy -c "Print CFBundleIdentifier" "$R/dist/Quantize AI.app/Contents/Info.plist"); defaults export $B u.plist; cp -a work/c keep
X=()
for z in 1000x680 1100x700 1024x640 1200x760 1001x681; do [ $z = 1024x640 ] && X=(-ApplePersistenceIgnoreState YES); n=resumed-$z-$RANDOM; rm -rf work/c; cp -a keep work/c; defaults import $B u.plist
( "$A" --capture $R/shots/$n.png --after 50 --pet off --scene none --appearance light --size $z --resume --section quantize --out $R/work/other $X > app.log 2>&1 & p=$!; for i in {1..50}; do sleep 0.5; kill -0 $p 2>/dev/null || { say "gone after $i half seconds"; break; }; done; if kill -0 $p; then say "cpu $(ps -o %cpu=,time= -p $p)"; rm -f smp.txt; sample $p 2 -file smp.txt >/dev/null 2>&1; [ -f smp.txt ] && { grep -c "mach_msg2_trap" smp.txt; sed -n "/Call graph/,/Thread_.*[0-9]$/p" smp.txt | sed "s/^[ +!:|]*//" | head -46 | cut -c1-130; }; fi; for i in {1..50}; do kill -0 $p 2>/dev/null || break; sleep 1; done; kill -9 $p 2>/dev/null )
say "$n picture $(ls shots | grep -c $n) files $(ls work/c/Smol | tr '\n' ' ')"; pkill llama; tail -5 app.log; done
tail -20 app.log; sleep 8; for f in ~/Library/Logs/DiagnosticReports/QuantizeAI*.ips; do echo "== $f"; python3 - "$f" <<'PY'
import json,sys
t=open(sys.argv[1]).read().split('\n',1)[1]; d=json.loads(t); print(d.get('exception'),d.get('termination'),d.get('asi'))
th=d['threads'][d.get('faultingThread',0)]; im=d['usedImages']
for f in th['frames'][:28]: print(im[f['imageIndex']].get('name'),f.get('symbol'),f.get('sourceLine'))
PY
done
say "after resume: $(ls work/c/Smol | tr '\n' ' ') other: $(ls work/other 2>&1)"
for f in shots/*.png; do n=$(basename $f .png); sips -Z 1300 -s format jpeg -s formatOptions 62 $f --out shots/$n.jpg >/dev/null 2>&1; echo "@@IMG $n"; base64 -i shots/$n.jpg | fold -w 4000; echo "@@END"; done
