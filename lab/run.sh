#!/bin/zsh
# Lab: stopped work really carries on. Not part of the product.
set -uo pipefail; setopt null_glob
cd "$(dirname "$0")/.."; R=$PWD; mkdir -p work models; export PATH=$HOME/venv/bin:$PATH
say() { print -r -- "@@SAY $*"; }
swift build -c release --product qai 2>&1 | grep -E "error:|Build of"; Q=$(swift build -c release --show-bin-path)/qai; [ -x $Q ] || exit 1; export QAI_RESOURCES=$R/Resources
$Q selftest | grep -v "^PASS"; say "selftest pass $($Q selftest | grep -c '^PASS')"
python -c "
from huggingface_hub import snapshot_download as s
s('Qwen/Qwen2.5-0.5B-Instruct', local_dir='models/qwen', allow_patterns=['*.json','*.safetensors','*.txt'])" 2>/dev/null
cp -a models/qwen models/other
B=work/brain; T=(teach models/qwen --brain $B --out work/t --ai none --iters 80 --no-eval --no-fuse)
( $Q $T > work/t.log 2>&1 & p=$!; while [ -z "$(echo $B/adapters/*/*0000020_adapters*)" ]; do sleep 0.5; kill -0 $p || break; done; kill -9 $p; pkill -f mlx_lm ); say "fine-tune killed"; tail -2 work/t.log
say "other model:"; $Q teach models/other --brain $B --out work/t --ai none --continue --no-eval --no-fuse 2>&1 | tail -2
D=$(ls $B/datasets | head -1); say "datasets $(ls $B/datasets | tr '\n' ' ')"; 
find $B/datasets | head; python - $B <<'PY'
import sys,json,pathlib,shutil
d=pathlib.Path(sys.argv[1])/'datasets'
for f in list(d.rglob('*')):   # a newer, unrelated dataset beside it
    if f.is_file() and 'sums' in str(f):
        t=pathlib.Path(str(f).replace('sums','other')); t.parent.mkdir(parents=True,exist_ok=True); x=f.read_text()
        if f.suffix=='.json':
            o=json.loads(x); o['id']='other'; o['name']='Other'
            for k in o:
                if k.lower().startswith('created'): o[k]=o[k]+1000 if isinstance(o[k],(int,float)) else '2030-01-01T00:00:00Z'
            x=json.dumps(o)
        t.write_text(x)
PY
say "datasets now $(ls $B/datasets | tr '\n' ' ')"
$Q $T --continue 2>&1 | grep -v "^   iter" | tail -6

python - $B <<'PY'
import sys,json,pathlib
for f in sorted((pathlib.Path(sys.argv[1])/'runs').glob('*.json'),key=lambda f:f.stat().st_mtime):
    r=json.loads(f.read_text()); print('run',r['id'],r['status'],'dataset',r['dataset'],'continues',r.get('continues'),'model',r['modelName'])
PY
