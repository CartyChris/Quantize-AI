#!/bin/zsh
# Rebuilds the bundled engines in Resources/bin from source, so nothing in the app has to be taken on trust.
#   llama-quantize, llama-server, llama-imatrix, llama-perplexity: llama.cpp (MIT), Metal, statically linked.
#   uv: Astral's official release (MIT / Apache-2.0).
# Usage: scripts/build_engines.sh [llama.cpp git ref]   (1.3.0 shipped llama.cpp build 11541, commit ce8c04021)
set -euo pipefail
cd "$(dirname "$0")/.."
REF="${1:-ce8c04021}"
WORK="$PWD/.build/engines"
mkdir -p "$WORK" Resources/bin
if [ ! -d "$WORK/llama.cpp" ]; then
  git clone https://github.com/unslothai/llama.cpp "$WORK/llama.cpp" || git clone https://github.com/ggml-org/llama.cpp "$WORK/llama.cpp"
fi
git -C "$WORK/llama.cpp" fetch --all --tags --quiet || true
# Unsloth rewrites its history, and commit ce8c04021 is no longer reachable there (checked January 2027). An official
# llama.cpp release stands in for it. The converter already in Resources/llama is then left as it is.
KEEP_CONVERTER=0
if ! git -C "$WORK/llama.cpp" checkout --quiet "$REF" 2>/dev/null; then
  FALLBACK=b13368
  echo "llama.cpp $REF can't be found any more. Building the official release $FALLBACK instead."
  git -C "$WORK/llama.cpp" fetch --quiet --depth 1 https://github.com/ggml-org/llama.cpp "refs/tags/$FALLBACK"
  git -C "$WORK/llama.cpp" checkout --quiet FETCH_HEAD
  KEEP_CONVERTER=1
fi
cmake -S "$WORK/llama.cpp" -B "$WORK/build" -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF -DGGML_METAL=ON -DGGML_METAL_EMBED_LIBRARY=ON -DLLAMA_CURL=OFF \
  -DGGML_NATIVE=OFF -DGGML_CPU_ARM_ARCH=armv8.4-a+dotprod+fp16   # runs on every Apple silicon Mac; a native build on an M4 uses instructions that M1 to M3 don't have
cmake --build "$WORK/build" --config Release -j --target llama-quantize llama-server llama-imatrix llama-perplexity
cp "$WORK"/build/bin/llama-{quantize,server,imatrix,perplexity} Resources/bin/
# The converter and gguf-py come from the same tree.
if [ "$KEEP_CONVERTER" = 0 ]; then
  rm -rf Resources/llama && mkdir -p Resources/llama
  cp -R "$WORK/llama.cpp/convert_hf_to_gguf.py" "$WORK/llama.cpp/gguf-py" "$WORK/llama.cpp/LICENSE" Resources/llama/
  [ -d "$WORK/llama.cpp/conversion" ] && cp -R "$WORK/llama.cpp/conversion" Resources/llama/
fi
if [ ! -x Resources/bin/uv ]; then
  curl -LsSf https://github.com/astral-sh/uv/releases/download/0.11.24/uv-aarch64-apple-darwin.tar.gz | tar -xz -C "$WORK"
  cp "$WORK/uv-aarch64-apple-darwin/uv" Resources/bin/uv
fi
shasum -a 256 Resources/bin/*
