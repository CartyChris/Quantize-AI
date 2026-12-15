# NVIDIA kit

Made by Quantize AI. It fine-tunes and serves a model on a **Linux machine with an NVIDIA GPU**. None of this runs on a Mac: CUDA,
bitsandbytes' GPU kernels, vLLM's GPU engine, TensorRT-LLM and GPU containers all need NVIDIA hardware.

You need an NVIDIA driver, Docker, and the NVIDIA Container Toolkit on that machine.

```
./kit.sh check     can this machine run it? (changes nothing)
./kit.sh train     build the CUDA image and fine-tune; survives a dropped connection
./kit.sh vllm      serve with vLLM            (or)
./kit.sh trtllm    serve with TensorRT-LLM
./kit.sh test      ask the running server one question
./kit.sh stop      stop both
```

- `data/` holds your training examples, `kit.env` your settings, `out/adapter` the LoRA, `out/merged` the finished model.
- Servers listen on 127.0.0.1 of that machine only. From your computer: `ssh -N -L 8000:127.0.0.1:8000 <host>`, then use
  `http://127.0.0.1:8000/v1`.
- Gated models: set `HF_TOKEN` in that machine's own environment. It is passed through, never written into this folder.
- FlashAttention kernels are built into PyTorch (SDPA) and are used by default. `FLASH_ATTN='1'` compiles the separate `flash-attn`
  package as well, which is slow to build and rarely changes results.
- The TensorRT-LLM image comes from NVIDIA's registry under NVIDIA's licence.

## What has and has not been tested

Checked on a Mac: the training script end to end on a tiny model with the same PyTorch, Transformers, PEFT and Accelerate versions as the
image; the logic of `kit.sh` against stand-ins for Docker and the GPU; that every pinned image and package version exists.
**Not tested by the author: anything on a real NVIDIA GPU**, including 4-bit loading, the Docker build and both servers. `kit.sh check` and
the GPU test inside `kit.sh train` are there to fail early and clearly if something is wrong.
