#!/bin/zsh
# A Hugging Face folder goes through the bundled converter into a GGUF the new engines can read.
set -uo pipefail
export QAI_RESOURCES="$PWD/mn/Quantize AI.app/Contents/Resources"
python3 -m venv ~/venv && ~/venv/bin/pip install -q mlx-lm numpy huggingface_hub torch sentencepiece tqdm pyyaml requests || exit 1
export PATH=$HOME/venv/bin:$PATH
python3 -c "
from huggingface_hub import snapshot_download as s
s('Qwen/Qwen2.5-0.5B-Instruct', local_dir='qwen', allow_patterns=['*.json','*.safetensors','*.txt'])" 2>/dev/null
LLAMA_ARG_DEVICE=none tool/qai run qwen --out wc --format gguf --steps Q4_K_M --budget 16 > c.txt 2>&1; c=$?; sed -n '/=== REPORT/,$p' c.txt; echo "@@ converted run exit $c"; find wc -name '*.gguf'; [ $c = 0 ] || tail -40 c.txt; exit $c
