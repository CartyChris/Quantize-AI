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
for s in library discover lab train nvidia brain chat compare activity; do shot sec-$s 5 --appearance dark --scene none --section $s --out $R/work; done
shot lab-open 12 --appearance dark --scene none --section lab --lab $R/models/hf --out $R/work
shot train-student 8 --appearance light --scene none --section train --student $R/models/hf --out $R/work
for f in shots/*.png; do n=$(basename $f .png); sips -Z 1300 -s format jpeg -s formatOptions 62 $f --out shots/$n.jpg >/dev/null 2>&1; echo "@@IMG $n"; base64 -i shots/$n.jpg | fold -w 4000; echo "@@END"; done
