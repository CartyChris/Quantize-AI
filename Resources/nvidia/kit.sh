#!/usr/bin/env bash
# Quantize AI — NVIDIA kit. Run this on a Linux machine with an NVIDIA GPU and Docker.
#   ./kit.sh check     is this machine able to run the kit? changes nothing
#   ./kit.sh train     build the CUDA image and fine-tune (keeps going if you disconnect)
#   ./kit.sh vllm      serve the result (or the base model) with vLLM
#   ./kit.sh trtllm    serve it with TensorRT-LLM instead
#   ./kit.sh test      ask the running server one question
#   ./kit.sh logs train|serve      ./kit.sh status      ./kit.sh stop
# Servers listen on this machine only (127.0.0.1); reach them through an SSH tunnel.
set -euo pipefail
cd "$(dirname "$0")"
# shellcheck source=/dev/null
source ./kit.env
VLLM_IMAGE="${VLLM_IMAGE:-vllm/vllm-openai:v0.35.0}"
TRTLLM_IMAGE="${TRTLLM_IMAGE:-nvcr.io/nvidia/tensorrt-llm/release:1.3.0}"
PORT="${PORT:-8000}"
HF_CACHE="${HF_HOME:-$HOME/.cache/huggingface}"
TRAIN="qai-$RUN_NAME-train" SERVE="qai-$RUN_NAME-serve" IMAGE="qai-train:$RUN_NAME"

say() { printf '%s\n' "$*"; }
die() { say "FAIL $*"; exit 1; }
bad=0
ok() { say "OK   $*"; }
no() { say "FAIL $*"; bad=1; }
warn() { say "WARN $*"; }

check() {
  [ "$(uname -s)" = Linux ] || no "This is $(uname -s), not Linux. CUDA, vLLM and TensorRT-LLM containers need Linux with an NVIDIA GPU."
  [ "$(uname -m)" = x86_64 ] || no "This machine is $(uname -m). The PyTorch training image is x86_64 only."
  if command -v nvidia-smi >/dev/null 2>&1 && gpus="$(nvidia-smi --query-gpu=name,memory.total,driver_version --format=csv,noheader 2>/dev/null)" && [ -n "$gpus" ]; then
    while IFS= read -r g; do ok "GPU: $g"; done <<<"$gpus"
    driver="$(head -1 <<<"$gpus" | awk -F', ' '{print $3}')"
    [ "${driver%%.*}" -ge 560 ] 2>/dev/null || warn "Driver $driver is older than 560. Training uses CUDA 12.6 and may still work; update it if the GPU test fails."
    [ "${driver%%.*}" -ge 580 ] 2>/dev/null || warn "Driver $driver is older than 580, which the CUDA 13 serving images need."
  else no "nvidia-smi found no working NVIDIA GPU."; fi
  if docker info >/dev/null 2>&1; then ok "Docker is running"
    if docker info 2>/dev/null | grep -qiE 'runtimes:.*nvidia|nvidia.com/gpu'; then ok "Docker can hand out GPUs"
    else no "Docker has no NVIDIA runtime. Install the NVIDIA Container Toolkit."; fi
  else no "Docker is not running, or this user may not use it."; fi
  free="$(df -Pk . | awk 'NR==2 {print int($4/1048576)}')"
  if [ "$free" -ge 60 ]; then ok "$free GB of disk free"; else warn "Only $free GB of disk free. The images alone need roughly 30 to 60 GB, plus the model."; fi
  [ -s data/train.jsonl ] && ok "$(grep -c . data/train.jsonl) training examples" || warn "No training data: you can serve the base model, but not train."
  [ "$bad" = 0 ] && say "READY" || say "NOT READY"
  return "$bad"
}

# The token is passed by name from this machine's own environment; it is never written into the kit.
common=(-v "$HF_CACHE:/root/.cache/huggingface" -e HF_TOKEN --ipc=host --ulimit memlock=-1)
running() { [ "$(docker inspect -f '{{.State.Running}}' "$1" 2>/dev/null)" = true ]; }

train() {
  check || die "Fix the problems above first."
  [ -s data/train.jsonl ] || die "data/train.jsonl is missing."
  running "$TRAIN" && die "Training is already running. Use: ./kit.sh logs train"
  base=pytorch/pytorch:2.10.0-cuda12.6-cudnn9-runtime
  [ "${FLASH_ATTN:-0}" = 1 ] && base=pytorch/pytorch:2.10.0-cuda12.6-cudnn9-devel
  docker build --build-arg BASE_IMAGE="$base" --build-arg FLASH_ATTN="${FLASH_ATTN:-0}" -t "$IMAGE" .
  docker run --rm --gpus all --entrypoint python "$IMAGE" -c 'import torch,sys; print("OK   PyTorch sees", torch.cuda.get_device_name(0)) if torch.cuda.is_available() else sys.exit("FAIL PyTorch cannot see the GPU inside the container")'
  mkdir -p out "$HF_CACHE"
  docker rm -f "$TRAIN" >/dev/null 2>&1 || true
  # Earlier results are set aside, so a failed run can never be mistaken for the model it was meant to replace.
  for d in merged adapter; do if [ -e "out/$d" ]; then mv "out/$d" "out/$d-before-$(date +%Y%m%d-%H%M%S)"; fi; done
  sed "s/='\(.*\)'$/=\1/" kit.env > out/train.env   # docker reads values literally, quotes included
  docker run -d --name "$TRAIN" --gpus all "${common[@]}" --env-file out/train.env \
    -v "$PWD/data:/kit/data:ro" -v "$PWD/out:/kit/out" ${LOCAL_BASE:+-v "$PWD/base:/kit/base:ro"} "$IMAGE" >/dev/null
  say "STARTED $TRAIN"
}

model_args() { # picks the trained model if there is one
  if [ -f out/merged/config.json ]; then mount=(-v "$PWD/out/merged:/model:ro"); target=/model
  elif [ -n "${LOCAL_BASE:-}" ]; then mount=(-v "$PWD/base:/model:ro"); target=/model
  else mount=(); target="$BASE_MODEL"; fi
  say "Serving ${target/\/model/the model in this kit}"
}

serve() {
  check || die "Fix the problems above first."
  running "$TRAIN" && die "Training still has the GPU. Wait for it, or stop it first."
  mkdir -p "$HF_CACHE"
  model_args
  docker rm -f "$SERVE" >/dev/null 2>&1 || true
  args=(-d --name "$SERVE" --gpus all "${common[@]}" -p "127.0.0.1:$PORT:8000" ${mount[@]+"${mount[@]}"})
  if [ "$1" = vllm ]; then
    docker run "${args[@]}" "$VLLM_IMAGE" "$target" --served-model-name "$RUN_NAME" --max-model-len "$SERVE_CTX" >/dev/null
  else
    docker run "${args[@]}" --ulimit stack=67108864 "$TRTLLM_IMAGE" trtllm-serve serve "$target" --host 0.0.0.0 --port 8000 --max_seq_len "$SERVE_CTX" --served_model_name "$RUN_NAME" >/dev/null
  fi
  say "STARTED $SERVE on 127.0.0.1:$PORT"
}

ask() {
  for _ in $(seq 1 "${WAIT:-180}"); do
    curl -fsS -m 3 "http://127.0.0.1:$PORT/v1/models" >/dev/null 2>&1 && break
    running "$SERVE" || { docker logs --tail 20 "$SERVE" 2>&1 || true; die "The server stopped. Its last lines are above."; }
    sleep 5
  done
  curl -fsS -m 120 "http://127.0.0.1:$PORT/v1/chat/completions" -H 'Content-Type: application/json' \
    -d "{\"model\":\"$RUN_NAME\",\"messages\":[{\"role\":\"user\",\"content\":\"Reply with one short sentence.\"}],\"max_tokens\":40}" || die "The server did not answer."
  say ""; say "ANSWERED"
}

case "${1:-help}" in
  check) check ;;
  train) train ;;
  vllm|trtllm) serve "$1" ;;
  test) ask ;;
  logs) case "${2:-train}" in train) docker logs -f "$TRAIN" 2>&1 ;; *) docker logs -f "$SERVE" 2>&1 ;; esac ;;
  status) docker ps -a --filter "name=qai-$RUN_NAME-" --format '{{.Names}}: {{.Status}}' ;;
  stop) docker rm -f "$TRAIN" "$SERVE" >/dev/null 2>&1 || true; say "STOPPED" ;;
  *) sed -n '2,11p' "$0" ;;
esac
