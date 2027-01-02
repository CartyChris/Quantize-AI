#!/bin/zsh
# Rebuilds the bundled engines in Resources/bin from source, so nothing in the app has to be taken on trust.
#   llama-quantize, llama-server, llama-imatrix, llama-perplexity: llama.cpp (MIT), Metal, statically linked.
#   uv: Astral's official release (MIT / Apache-2.0).
# Usage: scripts/build_engines.sh [llama.cpp git ref]   (default: llama.cpp build 11541, commit ce8c04021, as in every release since 1.3.0)
set -euo pipefail
cd "$(dirname "$0")/.."
REF="${1:-}"
EXTRA=()
WORK="$PWD/.build/engines"
mkdir -p "$WORK" Resources/bin
export MACOSX_DEPLOYMENT_TARGET=14.0   # the oldest macOS the app opens on; otherwise the engines only run on the macOS that built them
if [ -z "$REF" ]; then
  # Unsloth merges extra model families (Inkling, DiffusionGemma and more) into llama.cpp when it builds a release, so the
  # commit is in no branch. The exact tree is published with that release, and its converter is the one in Resources/llama.
  TAG=b11541-mix-2500203
  SRC="$WORK/llama.cpp-$TAG"
  EXTRA=(-DLLAMA_USE_PREBUILT_UI=OFF)   # the app doesn't contain llama-server's own web page, and today's download of it doesn't fit this version
  export GIT_CEILING_DIRECTORIES="$WORK"   # or the engines would carry this repository's commit as their version
  if [ ! -f "$SRC/CMakeLists.txt" ]; then
    curl -fsSL -o "$WORK/source.tar.gz" "https://github.com/unslothai/llama.cpp/releases/download/$TAG/llama.cpp-source-$TAG.tar.gz"
    echo "0d3f481f88f938ad443354ebe9dcf7f89d606836573db7f228d956c0de37ca34  $WORK/source.tar.gz" | shasum -a 256 -c -
    tar -xzf "$WORK/source.tar.gz" -C "$WORK"
  fi
else
  SRC="$WORK/llama.cpp"
  if [ ! -d "$SRC" ]; then
    git clone https://github.com/unslothai/llama.cpp "$SRC" || git clone https://github.com/ggml-org/llama.cpp "$SRC"
  fi
  git -C "$SRC" fetch --all --tags --quiet || true
  git -C "$SRC" checkout --quiet "$REF"
fi
BUILD="$SRC-build"   # one per source: CMake refuses a build folder that belongs to another source
cmake -S "$SRC" -B "$BUILD" -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF -DGGML_METAL=ON -DGGML_METAL_EMBED_LIBRARY=ON -DLLAMA_CURL=OFF "${EXTRA[@]}" \
  -DGGML_NATIVE=OFF -DGGML_CPU_ARM_ARCH=armv8.4-a+dotprod+fp16   # runs on every Apple silicon Mac; a native build on an M4 uses instructions that M1 to M3 don't have
cmake --build "$BUILD" --config Release -j --target llama-quantize llama-server llama-imatrix llama-perplexity
cp "$BUILD"/bin/llama-{quantize,server,imatrix,perplexity} Resources/bin/
# The converter and gguf-py come from the same tree. The ones in Resources/llama already match the default build.
if [ -n "$REF" ]; then
  rm -rf Resources/llama && mkdir -p Resources/llama
  cp -R "$SRC/convert_hf_to_gguf.py" "$SRC/gguf-py" "$SRC/LICENSE" Resources/llama/
  [ -d "$SRC/conversion" ] && cp -R "$SRC/conversion" Resources/llama/
fi
if [ ! -x Resources/bin/uv ]; then
  curl -LsSf https://github.com/astral-sh/uv/releases/download/0.11.24/uv-aarch64-apple-darwin.tar.gz | tar -xz -C "$WORK"
  cp "$WORK/uv-aarch64-apple-darwin/uv" Resources/bin/uv
fi
shasum -a 256 Resources/bin/*
