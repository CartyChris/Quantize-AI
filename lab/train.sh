#!/bin/zsh
set -uo pipefail; R=$PWD; export QAI_RESOURCES=$R/Resources PATH=$HOME/venv/bin:$PATH
swift build -c release --product qai 2>&1 | grep -E "error:|Build of"; Q=.build/release/qai; [ -x $Q ] || exit 1
$Q selftest | grep -v "^PASS"; $Q selftest | grep -c "^PASS"
python -c "
from huggingface_hub import snapshot_download as s
s('HuggingFaceTB/SmolLM2-135M-Instruct', local_dir='hf', allow_patterns=['*.json','*.safetensors','*.txt','*.jinja'])" 2>/dev/null
T=(teach hf --brain B --out O --ai none --iters 80 --no-eval)
$Q $T > a.log 2>&1 & p=$!
for i in {1..240}; do ls B/adapters/*/0000030_adapters.safetensors >/dev/null 2>&1 && break; kill -0 $p 2>/dev/null || break; sleep 0.5; done
kill -9 $p; pkill -f qai_train.py; sleep 1
echo "@@ after the forced quit"; tail -4 a.log; ls B/adapters/*
echo "@@ continue"; $Q $T --continue 2>&1 | grep -v "Iteration" | cut -c1-220; ls B/adapters/* O 2>&1 | head -30
echo "@@ nothing left to continue"; $Q $T --continue; echo "exit $?"
python - <<'P'
import json,glob
for f in glob.glob('B/runs/*.json'):
    r=json.load(open(f)); print(r['id'],r['status'],r.get('continues'),r.get('checkpointIter'),[p['iter'] for p in r['loss']][:3],[p['iter'] for p in r['loss']][-2:],r.get('bestIter'))
P
