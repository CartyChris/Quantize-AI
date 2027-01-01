#!/bin/zsh
# Lab: stopped work really carries on. Not part of the product.
set -uo pipefail; setopt null_glob
cd "$(dirname "$0")/.."; R=$PWD; mkdir -p work models; export PATH=$HOME/venv/bin:$PATH
say() { print -r -- "@@SAY $*"; }
swift build -c release --product QuantizeAI 2>&1 | grep -E "error:|Build of"
swift build -c release --product qai 2>&1 | grep -E "error:|Build of"; Q=$(swift build -c release --show-bin-path)/qai; [ -x $Q ] || exit 1; export QAI_RESOURCES=$R/Resources
$Q selftest | grep -v "^PASS"; say "selftest pass $($Q selftest | grep -c '^PASS')"
python -c "
from huggingface_hub import snapshot_download as s
s('Qwen/Qwen2.5-0.5B-Instruct', local_dir='models/qwen', allow_patterns=['*.json','*.safetensors','*.txt'])" 2>/dev/null
cp -a models/qwen models/other
M=(run models/qwen --out work/m --format mlx --steps 8bit,4bit --budget 16 --no-probes --chunks 40)
( $Q $M > work/k.log 2>&1 & p=$!; while [ -z "$(echo work/m/*/*.partial.json)" ]; do sleep 0.05; kill -0 $p || break; done; kill -9 $p; pkill -f qai_mlx ); say "killed while measuring: $(ls work/m/* | tr '\n' ' ')"
$Q $M 2>&1 | grep -v "%" | cut -c1-200; say "after: $(ls work/m/* | tr '\n' ' ')"
B=work/brain; T=(teach models/qwen --brain $B --out work/t --ai none --iters 80 --no-eval --no-fuse)
( $Q $T > work/t.log 2>&1 & p=$!; while ! ls $B/adapters/*/*0000020_adapters* >/dev/null 2>&1; do sleep 0.5; kill -0 $p || break; done; kill -9 $p; pkill -f mlx_lm ); say "fine-tune killed"; tail -2 work/t.log
say "other model:"; $Q teach models/other --brain $B --out work/t --ai none --continue --no-eval --no-fuse 2>&1 | tail -2
D=$(ls $B/datasets | head -1); say "datasets $(ls $B/datasets | tr '\n' ' ')"; 
$Q $T --continue 2>&1 | grep -v "^   iter" | tail -6
