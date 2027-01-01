#!/bin/zsh
# Lab: build, time and photograph the app on a GitHub Mac. Not part of the product.
set -uo pipefail
cd "$(dirname "$0")/.."; R=$PWD; mkdir -p shots work models
say() { print -r -- "@@SAY $*"; }
t() { local n=$1; shift; local a=$(python3 -c 'import time;print(time.time())'); "$@"; local c=$?; say "$n $(python3 -c "import time;print(round(time.time()-$a,2))")s exit=$c"; return $c; }
sysctl -n machdep.cpu.brand_string hw.memsize hw.ncpu; xcodebuild -version; swift --version 2>&1 | head -1
[ -f models/Smol-f16.gguf ] || curl -fsSL -o models/Smol-f16.gguf https://huggingface.co/bartowski/SmolLM2-135M-Instruct-GGUF/resolve/main/SmolLM2-135M-Instruct-f16.gguf
ls -la models
t build-qai swift build -c release --product qai 2>&1 | grep -E "error|warning: unused|Compiling|Build|SAY" | tail -15
swift build -c release --product QuantizeAI 2>&1 | grep -E 'error:|Build of' | sort -u | head -20
[ -x .build/release/QuantizeAI ] && [ -x .build/release/qai ] || exit 1
Q=$(swift build -c release --show-bin-path)/qai; export QAI_RESOURCES=$R/Resources
$Q selftest | tail -40
ls models/hf/config.json 2>/dev/null || ~/venv/bin/python -c "
from huggingface_hub import snapshot_download
snapshot_download('HuggingFaceTB/SmolLM2-135M-Instruct', local_dir='models/hf', allow_patterns=['*.json','*.safetensors','*.txt','*.jinja'])"
export PATH=$HOME/venv/bin:$PATH
$Q inspect models/Smol-f16.gguf | head -12
export LLAMA_ARG_DEVICE=none   # the virtual GPU of this runner can't run llama.cpp; both versions are timed on the processor
L=Q8_0,Q5_K_M,Q4_K_M; X=8bit,6bit,4bit,3bit
t gguf-run $Q run models/Smol-f16.gguf --out work/g --steps $L --budget 16 2>&1 | grep -v "%\|\$ "
t gguf-rerun $Q run models/Smol-f16.gguf --out work/g --steps $L --budget 16 2>&1 | tail -12
t mlx-run $Q run models/hf --out work/m --format mlx --steps $X --budget 16 --no-probes 2>&1 | grep -v "%"
t mlx-run2 $Q run models/hf --out work/m2 --format mlx --steps $X --budget 16 --no-probes 2>&1 | grep SAY
( $Q run models/Smol-f16.gguf --out work/k --steps $L --budget 16 > work/kill.log 2>&1 & p=$!; while ! grep -q "Q5_K_M. done" work/kill.log; do sleep 0.3; kill -0 $p || break; done; sleep 1; kill -9 $p )
say "killed after $(grep -c '. done' work/kill.log) steps"
t gguf-after-kill $Q run models/Smol-f16.gguf --out work/k --steps $L --budget 16 2>&1 | grep -v "%\|\$ "
head -c 200000000 models/Smol-f16.gguf > models/cut.gguf; $Q inspect models/cut.gguf | grep problem; rm models/cut.gguf
( unset LLAMA_ARG_DEVICE; t gpu-fallback $Q run models/Smol-f16.gguf --out work/f --steps Q4_K_M --budget 16 --no-imatrix 2>&1 | grep -v "%\|\$ " | cut -c1-200 )
cat work/g/*/REPORT.md work/m/*/REPORT.md
OUT=$R/dist BUNDLE_ID=ai.quantize.lab THUMBS=1 t build-app scripts/build_app.sh 2>&1 | tail -12
A="$R/dist/Quantize AI.app/Contents/MacOS/QuantizeAI"
shot() { local n=$1 after=$2; shift 2; ( "$A" --capture $R/shots/$n.png --after $after --pet off "$@" >/dev/null 2>&1 & p=$!; for i in {1..$((after+25))}; do kill -0 $p 2>/dev/null || break; sleep 1; done; kill -9 $p 2>/dev/null ); ls -la $R/shots/$n.png 2>&1 | awk '{print "@@SAY shot",$5,$9}'; }
for ap in dark light; do
  shot quantize-hero-$ap 6 --appearance $ap --section quantize --scene none --out $R/work/g
  shot quantize-attached-$ap 7 --appearance $ap --scene none --attach $R/models/Smol-f16.gguf --out $R/work/u
done
shot quantize-running 9 --appearance dark --scene none --attach $R/models/Smol-f16.gguf --out $R/work/ui1 --steps $L --start
shot quantize-done 110 --appearance light --scene none --attach $R/models/Smol-f16.gguf --out $R/work/ui2 --steps $L --start
shot quantize-kept 12 --appearance dark --scene none --attach $R/models/Smol-f16.gguf --out $R/work/g --steps $L --start
defaults write ai.quantize.lab unfinishedRun -data "$(python3 - "$R" <<'PY'
import json,sys
R=sys.argv[1]
st=lambda l:dict(label=l,format='gguf',quant=l,bpw=5,enabled=True,needsImatrix=False,quality='Great',rationale='',overrides=[],fromAI=False)
print(json.dumps(dict(path=R+'/models/Smol-f16.gguf',name='SmolLM2 135M Instruct',format='gguf',budgetGB=16,context=8192,ladder=[st('Q8_0'),st('Q5_K_M'),st('Q4_K_M')],goal='',outputRoot=R+'/work/g',finished=['Q8_0'],startedAt=820000000)).encode().hex())
PY
)"
shot hero-unfinished 6 --appearance light --section quantize --scene none --out $R/work/g
head -c 200000000 models/Smol-f16.gguf > models/cut.gguf
shot quantize-cut 7 --appearance light --scene none --attach $R/models/cut.gguf --out $R/work/u
for s in library discover lab train nvidia brain chat compare activity; do shot sec-$s 5 --appearance dark --scene none --section $s --out $R/work; done
shot lab-open 12 --appearance dark --scene none --section lab --lab $R/models/hf --out $R/work
shot train-student 8 --appearance light --scene none --section train --student $R/models/hf --out $R/work
for f in shots/*.png; do n=$(basename $f .png); sips -Z 1300 -s format jpeg -s formatOptions 62 $f --out shots/$n.jpg >/dev/null 2>&1; echo "@@IMG $n"; base64 -i shots/$n.jpg | fold -w 4000; echo "@@END"; done
